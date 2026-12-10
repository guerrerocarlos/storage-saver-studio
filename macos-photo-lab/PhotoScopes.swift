import CoreGraphics
import Foundation
import SwiftUI

enum PhotoScopeMode:String,CaseIterable,Identifiable {
    case none="None"
    case histogram="Histogram"
    case waveform="Luma Waveform"
    case rgbParade="RGB Parade"
    case vectorscope="Vectorscope"
    var id:Self {self}
    var detail:String {
        switch self {
        case .none:return ""
        case .histogram:return "Luma + RGB levels · relative density"
        case .waveform:return "Luma level vs. horizontal image position · 0–100"
        case .rgbParade:return "Separate red, green and blue levels · 0–100"
        case .vectorscope:return "Center = neutral · radius = saturation · 75% targets"
        }
    }
}

/// Scope remains pinned while the editor is visible; short panels retain
/// enough room for the editor scroll area.
enum ScopePanelLayout {
    static let horizontalInset=10.0
    static let headerHeight=32.0
    static let sectionSpacing=18.0
    // The centered heading already has about 10 points beneath its text.
    static let headerToSectionSpacing=sectionSpacing-10
    static let minimumPlotHeight=84.0
    static let resizeHandleHeight=8.0
    static func plotHeight(available:Double,visible:Bool,preferred:Double=0)->Double {
        guard visible else{return 0}
        let maximum=max(minimumPlotHeight,available-headerHeight-resizeHandleHeight-1-120)
        let desired=preferred>0 ? preferred:min(260,available*0.27)
        return min(maximum,max(minimumPlotHeight,desired))
    }
}

/// One pass over the sampled image produces all four scopes. The histogram
/// measures level distribution; waveform bins retain horizontal position.
struct ScopeAccumulator {
    static let levels=256
    static let waveformWidth=256
    static let paradeWidth=128
    private(set) var histogram=Array(repeating:Array(repeating:0,count:levels),count:4)
    private(set) var waveform=Array(repeating:0,count:waveformWidth*levels)
    private(set) var parade=Array(repeating:Array(repeating:0,count:paradeWidth*levels),count:3)
    private(set) var vectorscope=VectorscopeHistogram()
    private(set) var sampleCount=0

    static func luma(red:Double,green:Double,blue:Double)->Double {
        0.2126*red+0.7152*green+0.0722*blue
    }
    static func level(_ value:Double)->Int {max(0,min(levels-1,Int((value*Double(levels-1)).rounded())))}
    static func column(_ x:Double,width:Int)->Int {max(0,min(width-1,Int((x*Double(width-1)).rounded())))}
    static func densityIndex(level:Int,column:Int,width:Int)->Int {(levels-1-level)*width+column}
    mutating func sample(red:Double,green:Double,blue:Double,x:Double) {
        let y=Self.level(Self.luma(red:red,green:green,blue:blue))
        let r=Self.level(red),g=Self.level(green),b=Self.level(blue)
        histogram[0][y]+=1;histogram[1][r]+=1;histogram[2][g]+=1;histogram[3][b]+=1
        let column=Self.column(x,width:Self.waveformWidth)
        waveform[Self.densityIndex(level:y,column:column,width:Self.waveformWidth)]+=1
        let px=Self.column(x,width:Self.paradeWidth)
        parade[0][Self.densityIndex(level:r,column:px,width:Self.paradeWidth)]+=1
        parade[1][Self.densityIndex(level:g,column:px,width:Self.paradeWidth)]+=1
        parade[2][Self.densityIndex(level:b,column:px,width:Self.paradeWidth)]+=1
        vectorscope.sample(red:red,green:green,blue:blue)
        sampleCount+=1
    }
    private static func densityImage(_ planes:[[Int]],width:Int,colors:[(Double,Double,Double)])->CGImage? {
        let height=levels,totalWidth=width*planes.count
        guard let space=CGColorSpace(name:CGColorSpace.sRGB) else{return nil}
        var rgba=[UInt8](repeating:0,count:totalWidth*height*4)
        for (planeIndex,plane) in planes.enumerated() {
            let peak=plane.max() ?? 0
            guard peak>0 else{continue}
            let normalizer=log1p(Double(peak)),color=colors[planeIndex]
            for i in plane.indices where plane[i]>0 {
                let alpha=0.16+0.84*sqrt(log1p(Double(plane[i]))/normalizer)
                let offset=((i/width)*totalWidth+planeIndex*width+i%width)*4
                rgba[offset]=UInt8((255*alpha*color.0).rounded())
                rgba[offset+1]=UInt8((255*alpha*color.1).rounded())
                rgba[offset+2]=UInt8((255*alpha*color.2).rounded())
                rgba[offset+3]=UInt8((255*alpha).rounded())
            }
        }
        guard let provider=CGDataProvider(data:Data(rgba) as CFData) else{return nil}
        return CGImage(width:totalWidth,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:totalWidth*4,
                       space:space,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent)
    }
    func analysis()->ScopeAnalysis? {
        guard sampleCount>0,let vector=vectorscope.plot(),
              let luma=Self.densityImage([waveform],width:Self.waveformWidth,colors:[(0.88,0.92,0.90)]),
              let rgb=Self.densityImage(parade,width:Self.paradeWidth,colors:[(1,0.32,0.32),(0.30,0.95,0.45),(0.36,0.58,1)]) else{return nil}
        return ScopeAnalysis(histogram:histogram,waveform:luma,rgbParade:rgb,vectorscope:vector.image,sampleCount:sampleCount)
    }
    static func calculate(data:Data,bitmap:CGImage?=nil)->ScopeAnalysis? {
        guard let image=bitmap.map({ScopePixels.decode(image:$0)}) ?? ScopePixels.decode(data:data) else{return nil}
        var accumulator=Self()
        for i in stride(from:0,to:image.rgba.count,by:4) {
            if i%16384==0 && Task.isCancelled {return nil}
            let alpha=Double(image.rgba[i+3])
            if alpha>0 {
                let x=Double((i/4)%image.width)/Double(max(1,image.width-1))
                accumulator.sample(red:Double(image.rgba[i])/alpha,green:Double(image.rgba[i+1])/alpha,
                                   blue:Double(image.rgba[i+2])/alpha,x:x)
            }
        }
        return accumulator.analysis()
    }
}

struct ScopeAnalysis:@unchecked Sendable {
    let histogram:[[Int]]
    let waveform:CGImage
    let rgbParade:CGImage
    let vectorscope:CGImage
    let sampleCount:Int
}

/// Keep recent results across sidebar-mode changes and comparison holds.
@MainActor final class ScopeStore:ObservableObject {
    @Published private(set) var cache:[UUID:ScopeAnalysis]=[:]
    @Published private(set) var failedID:UUID?
    @Published private(set) var latest:ScopeAnalysis?
    @Published private(set) var dragInput:ScopeInput?
    func setDragInput(_ input:ScopeInput?) {if dragInput != input {dragInput=input}}
    private var recent:[UUID]=[]
    func load(_ input:ScopeInput?) async {
        guard let input=input,!Task.isCancelled else{return}
        if let cached=cache[input.id] {
            latest=cached
            failedID=nil
            recent.removeAll{$0==input.id};recent.append(input.id)
            return
        }
        let task=Task.detached(priority:.utility){ScopeAccumulator.calculate(data:input.data,bitmap:input.image)}
        let result=await withTaskCancellationHandler(operation:{await task.value},onCancel:{task.cancel()})
        guard !Task.isCancelled else{return}
        guard let result=result else{failedID=input.id;return}
        failedID=nil
        cache[input.id]=result
        latest=result
        recent.removeAll{$0==input.id};recent.append(input.id)
        while recent.count>3 {cache.removeValue(forKey:recent.removeFirst())}
    }
    /// Keep the previous plot until the requested preview's analysis is ready.
    func displayed(input:ScopeInput?,hasPhoto:Bool)->ScopeAnalysis? {
        guard hasPhoto else{return nil}
        return input.flatMap{cache[$0.id]} ?? latest
    }
}

struct PhotoScopePlot:View {
    let mode:PhotoScopeMode
    let input:ScopeInput?
    let hasPhoto:Bool
    @ObservedObject var store:ScopeStore
    var isComparing=false
    private var effectiveInput:ScopeInput? {isComparing ? input:(store.dragInput ?? input)}
    private var analysis:ScopeAnalysis? {store.displayed(input:effectiveInput,hasPhoto:hasPhoto)}
    private let targets:[(label:String,r:Double,g:Double,b:Double)]=[
        ("R",1,0,0),("Y",1,1,0),("G",0,1,0),("C",0,1,1),("B",0,0,1),("M",1,0,1)
    ]

    var body:some View {
        VStack(spacing:3) {
            ZStack {
                RoundedRectangle(cornerRadius:6).fill(Color(white:0.035))
                Canvas {ctx,size in
                    switch mode {
                    case .none:break
                    case .histogram:drawHistogram(ctx,size)
                    case .waveform:drawWaveform(ctx,size,parade:false)
                    case .rgbParade:drawWaveform(ctx,size,parade:true)
                    case .vectorscope:drawVectorscope(ctx,size)
                    }
                }.accessibilityLabel(mode.rawValue+" scope")
                if !hasPhoto || (analysis==nil && effectiveInput != nil && effectiveInput?.id==store.failedID) {
                    Text(!hasPhoto ? "Drop a photo to view scopes":"Scope unavailable")
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(6).background(Color(white:0.105),in:Capsule())
                }
            }
            Text(mode.detail).font(.caption2).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .task(id:effectiveInput?.id) {await store.load(effectiveInput)}
    }

    private func drawHistogram(_ ctx:GraphicsContext,_ size:CGSize) {
        let frame=CGRect(x:7,y:6,width:max(1,size.width-14),height:max(1,size.height-22))
        for i in 0...4 {
            let x=frame.minX+frame.width*Double(i)/4
            var line=Path();line.move(to:CGPoint(x:x,y:frame.minY));line.addLine(to:CGPoint(x:x,y:frame.maxY))
            ctx.stroke(line,with:.color(.white.opacity(0.13)),lineWidth:1)
        }
        ctx.draw(Text("0").font(.caption2.monospacedDigit()).foregroundStyle(.secondary),at:CGPoint(x:frame.minX,y:frame.maxY+8),anchor:.leading)
        ctx.draw(Text("255").font(.caption2.monospacedDigit()).foregroundStyle(.secondary),at:CGPoint(x:frame.maxX,y:frame.maxY+8),anchor:.trailing)
        guard let analysis=analysis else{return}
        let peak=max(1,analysis.histogram.flatMap{$0}.max() ?? 1)
        let colors:[Color]=[.white,Color(red:1,green:0.34,blue:0.34),Color(red:0.34,green:0.94,blue:0.45),Color(red:0.36,green:0.58,blue:1)]
        for (channel,bins) in analysis.histogram.enumerated().reversed() {
            var line=Path()
            for (i,count) in bins.enumerated() {
                let p=CGPoint(x:frame.minX+frame.width*Double(i)/Double(max(1,bins.count-1)),
                              y:frame.maxY-frame.height*sqrt(Double(count)/Double(peak)))
                if i==0 {line.move(to:p)} else {line.addLine(to:p)}
            }
            var fill=line;fill.addLine(to:CGPoint(x:frame.maxX,y:frame.maxY));fill.addLine(to:CGPoint(x:frame.minX,y:frame.maxY));fill.closeSubpath()
            ctx.fill(fill,with:.color(colors[channel].opacity(channel==0 ? 0.10:0.17)))
            ctx.stroke(line,with:.color(colors[channel].opacity(0.88)),lineWidth:0.8)
        }
    }

    private func drawWaveform(_ ctx:GraphicsContext,_ size:CGSize,parade:Bool) {
        let frame=CGRect(x:27,y:9,width:max(1,size.width-34),height:max(1,size.height-24))
        for i in 0...4 {
            let y=frame.maxY-frame.height*Double(i)/4
            var line=Path();line.move(to:CGPoint(x:frame.minX,y:y));line.addLine(to:CGPoint(x:frame.maxX,y:y))
            ctx.stroke(line,with:.color(.white.opacity(0.17)),lineWidth:1)
            ctx.draw(Text("\(i*25)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                     at:CGPoint(x:frame.minX-4,y:y),anchor:.trailing)
        }
        if let image=parade ? analysis?.rgbParade:analysis?.waveform {
            ctx.draw(Image(decorative:image,scale:1).interpolation(.none),in:frame)
        }
        if parade {
            let colors:[Color]=[.red,.green,.blue]
            for i in 0..<3 {
                let x=frame.minX+frame.width*(Double(i)+0.5)/3
                ctx.draw(Text(["R","G","B"][i]).font(.caption2.weight(.semibold)).foregroundStyle(colors[i]),
                         at:CGPoint(x:x,y:frame.maxY+8))
                if i>0 {
                    let edge=frame.minX+frame.width*Double(i)/3
                    var line=Path();line.move(to:CGPoint(x:edge,y:frame.minY));line.addLine(to:CGPoint(x:edge,y:frame.maxY))
                    ctx.stroke(line,with:.color(.white.opacity(0.22)),lineWidth:1)
                }
            }
        }
    }

    private func drawVectorscope(_ ctx:GraphicsContext,_ size:CGSize) {
        let side=max(1,min(size.width,size.height)-24)
        let frame=CGRect(x:(size.width-side)/2,y:(size.height-side)/2,width:side,height:side)
        let center=CGPoint(x:frame.midX,y:frame.midY),scale=side/(2*VectorscopeHistogram.extent)
        func point(_ cb:Double,_ cr:Double)->CGPoint {CGPoint(x:center.x+cb*scale,y:center.y-cr*scale)}
        for level in [0.15,0.30,0.45,0.60] {
            let radius=level*scale
            ctx.stroke(Path(ellipseIn:CGRect(x:center.x-radius,y:center.y-radius,width:radius*2,height:radius*2)),
                       with:.color(.white.opacity(level==0.60 ? 0.25:0.11)),lineWidth:1)
        }
        var axes=Path()
        axes.move(to:point(-0.60,0));axes.addLine(to:point(0.60,0))
        axes.move(to:point(0,-0.60));axes.addLine(to:point(0,0.60))
        ctx.stroke(axes,with:.color(.white.opacity(0.20)),style:StrokeStyle(lineWidth:1,dash:[3,4]))
        if let image=analysis?.vectorscope {
            ctx.draw(Image(decorative:image,scale:1).interpolation(.none),in:frame)
        }
        for target in targets {
            let chroma=VectorscopeHistogram.chroma(red:target.r,green:target.g,blue:target.b)
            let p=point(chroma.x*0.75,chroma.y*0.75)
            let color=Color(red:target.r*0.8+0.2,green:target.g*0.8+0.2,blue:target.b*0.8+0.2)
            ctx.stroke(Path(CGRect(x:p.x-3,y:p.y-3,width:6,height:6)),with:.color(color.opacity(0.85)),lineWidth:1)
            let label=point(chroma.x*0.98,chroma.y*0.98)
            ctx.draw(Text(target.label).font(.caption2.weight(.semibold)).foregroundStyle(color),at:label)
        }
        ctx.fill(Path(ellipseIn:CGRect(x:center.x-1.5,y:center.y-1.5,width:3,height:3)),with:.color(.white.opacity(0.7)))
    }
}
