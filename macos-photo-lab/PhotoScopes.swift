import CoreGraphics
import CoreText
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
    func analysis(palette:ThemePalette = .init())->ScopeAnalysis? {
        func rgb(_ name:String)->(Double,Double,Double) {
            let color=palette[name]
            return (color.red,color.green,color.blue)
        }
        guard sampleCount>0,let vector=vectorscope.plot(neutral:rgb("scope.vectorInk")),
              let luma=Self.densityImage([waveform],width:Self.waveformWidth,colors:[rgb("scope.waveform")]),
              let rgb=Self.densityImage(parade,width:Self.paradeWidth,colors:["scope.red","scope.green","scope.blue"].map(rgb)) else{return nil}
        return ScopeAnalysis(histogram:histogram,waveform:luma,rgbParade:rgb,vectorscope:vector.image,sampleCount:sampleCount)
    }
    static func calculate(data:Data,bitmap:CGImage?=nil,palette:ThemePalette = .init())->ScopeAnalysis? {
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
        return accumulator.analysis(palette:palette)
    }
}

struct ScopeAnalysis:@unchecked Sendable {
    let histogram:[[Int]]
    let waveform:CGImage
    let rgbParade:CGImage
    let vectorscope:CGImage
    let sampleCount:Int
}

/// A bounded, quantized logical size keeps resizing inexpensive. The
/// renderer uses a 2× bitmap; the view only composites that immutable image.
struct ScopePlotSize:Equatable {
    let width:Int
    let height:Int
    init(_ size:CGSize) {
        func dimension(_ value:Double)->Int {max(32,min(800,Int((value/8).rounded())*8))}
        width=dimension(size.width);height=dimension(size.height)
    }
}
struct ScopePlotConfiguration:Equatable {
    let input:ScopeInput?
    let mode:PhotoScopeMode
    let size:ScopePlotSize
    let hasPhoto:Bool
    let isComparing:Bool
    var palette=ThemePalette()
}
struct ScopePlotKey:Equatable {
    let inputID:UUID
    let mode:PhotoScopeMode
    let size:ScopePlotSize
    var palette=ThemePalette()
}
struct ScopePlotRequest:Equatable {
    let input:ScopeInput
    let mode:PhotoScopeMode
    let size:ScopePlotSize
    var palette=ThemePalette()
    var key:ScopePlotKey {.init(inputID:input.id,mode:mode,size:size,palette:palette)}
}
struct ScopePlotFrame {
    let key:ScopePlotKey
    let image:CGImage
}

/// All curve construction, grid geometry, font shaping and bitmap drawing
/// happens on the scope queue. No Canvas or SwiftUI Path work on the UI thread.
enum ScopeRasterRenderer {
    static func render(_ analysis:ScopeAnalysis,mode:PhotoScopeMode,size:ScopePlotSize,palette:ThemePalette = .init())->CGImage? {
        dispatchPrecondition(condition:.notOnQueue(.main))
        guard mode != .none,let space=CGColorSpace(name:CGColorSpace.sRGB),
              let ctx=CGContext(data:nil,width:size.width*2,height:size.height*2,bitsPerComponent:8,
                bytesPerRow:size.width*8,space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else{return nil}
        ctx.scaleBy(x:2,y:2)
        let w=Double(size.width),h=Double(size.height)
        func line(_ a:CGPoint,_ b:CGPoint,alpha:Double=0.17) {
            ctx.setStrokeColor(palette["scope.grid"].cg(alpha:alpha));ctx.setLineWidth(1)
            ctx.move(to:a);ctx.addLine(to:b);ctx.strokePath()
        }
        func label(_ text:String,_ point:CGPoint,tint:CGColor?=nil,align:Double=0.5) {
            let font=CTFontCreateWithName("Helvetica" as CFString,10,nil)
            let attributed=NSAttributedString(string:text,attributes:[
                NSAttributedString.Key(kCTFontAttributeName as String):font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String):tint ?? palette["scope.label"].cg()])
            let textLine=CTLineCreateWithAttributedString(attributed)
            let width=CTLineGetTypographicBounds(textLine,nil,nil,nil)
            ctx.textMatrix = .identity
            ctx.textPosition=CGPoint(x:point.x-width*align,y:point.y-3.5)
            CTLineDraw(textLine,ctx)
        }
        switch mode {
        case .none:return nil
        case .histogram:
            let frame=CGRect(x:7,y:16,width:max(1,w-14),height:max(1,h-22))
            for i in 0...4 {
                let x=frame.minX+frame.width*Double(i)/4
                line(CGPoint(x:x,y:frame.minY),CGPoint(x:x,y:frame.maxY),alpha:0.13)
            }
            label("0",CGPoint(x:frame.minX,y:8),align:0)
            label("255",CGPoint(x:frame.maxX,y:8),align:1)
            let peak=max(1,analysis.histogram.reduce(0){max($0,$1.max() ?? 0)})
            let colors=["scope.histogramLuma","scope.histogramRed","scope.histogramGreen","scope.blue"].map { palette[$0] }
            for (channel,bins) in analysis.histogram.enumerated().reversed() {
                let curve=CGMutablePath()
                for (i,count) in bins.enumerated() {
                    let p=CGPoint(x:frame.minX+frame.width*Double(i)/Double(max(1,bins.count-1)),
                                  y:frame.minY+frame.height*sqrt(Double(count)/Double(peak)))
                    if i==0 {curve.move(to:p)} else {curve.addLine(to:p)}
                }
                let fill=curve.mutableCopy()!
                fill.addLine(to:CGPoint(x:frame.maxX,y:frame.minY));fill.addLine(to:CGPoint(x:frame.minX,y:frame.minY));fill.closeSubpath()
                let c=colors[channel]
                ctx.addPath(fill);ctx.setFillColor(c.cg(alpha:channel==0 ? 0.10:0.17));ctx.fillPath()
                ctx.addPath(curve);ctx.setStrokeColor(c.cg(alpha:0.88));ctx.setLineWidth(0.8);ctx.strokePath()
            }
        case .waveform,.rgbParade:
            let frame=CGRect(x:27,y:15,width:max(1,w-34),height:max(1,h-24))
            for i in 0...4 {
                let y=frame.minY+frame.height*Double(i)/4
                line(CGPoint(x:frame.minX,y:y),CGPoint(x:frame.maxX,y:y))
                label("\(i*25)",CGPoint(x:frame.minX-4,y:y),align:1)
            }
            ctx.interpolationQuality = .none
            ctx.draw(mode == .rgbParade ? analysis.rgbParade:analysis.waveform,in:frame)
            if mode == .rgbParade {
                let colors=["scope.red","scope.green","scope.blue"].map { palette[$0].cg() }
                for i in 0..<3 {
                    let x=frame.minX+frame.width*(Double(i)+0.5)/3
                    label(["R","G","B"][i],CGPoint(x:x,y:7),tint:colors[i])
                    if i>0 {
                        let edge=frame.minX+frame.width*Double(i)/3
                        line(CGPoint(x:edge,y:frame.minY),CGPoint(x:edge,y:frame.maxY),alpha:0.22)
                    }
                }
            }
        case .vectorscope:
            let side=max(1,min(w,h)-24)
            let frame=CGRect(x:(w-side)/2,y:(h-side)/2,width:side,height:side)
            let center=CGPoint(x:frame.midX,y:frame.midY),scale=side/(2*VectorscopeHistogram.extent)
            func point(_ cb:Double,_ cr:Double)->CGPoint {CGPoint(x:center.x+cb*scale,y:center.y+cr*scale)}
            for level in [0.15,0.30,0.45,0.60] {
                let radius=level*scale
                ctx.setStrokeColor(palette["scope.grid"].cg(alpha:level==0.60 ? 0.25:0.11));ctx.setLineWidth(1)
                ctx.strokeEllipse(in:CGRect(x:center.x-radius,y:center.y-radius,width:radius*2,height:radius*2))
            }
            ctx.setLineDash(phase:0,lengths:[3,4])
            line(point(-0.60,0),point(0.60,0),alpha:0.2)
            line(point(0,-0.60),point(0,0.60),alpha:0.2)
            ctx.setLineDash(phase:0,lengths:[])
            ctx.interpolationQuality = .none;ctx.draw(analysis.vectorscope,in:frame)
            let targets:[(String,Double,Double,Double)]=[("R",1,0,0),("Y",1,1,0),("G",0,1,0),("C",0,1,1),("B",0,0,1),("M",1,0,1)]
            for (name,r,g,b) in targets {
                let chroma=VectorscopeHistogram.chroma(red:r,green:g,blue:b)
                let p=point(chroma.x*0.75,chroma.y*0.75)
                let tint=palette["scope.target."+name].cg()
                ctx.setStrokeColor(tint);ctx.setLineWidth(1);ctx.stroke(CGRect(x:p.x-3,y:p.y-3,width:6,height:6))
                label(name,point(chroma.x*0.98,chroma.y*0.98),tint:tint)
            }
            ctx.setFillColor(palette["scope.grid"].cg(alpha:0.7));ctx.fillEllipse(in:CGRect(x:center.x-1.5,y:center.y-1.5,width:3,height:3))
        }
        return ctx.makeImage()
    }
}

/// The serial worker owns all analysis and raster caches. Only one job
/// runs at a time, with the latest pending request replacing older ones.
final class ScopeRasterWorker:@unchecked Sendable {
    private var cache:[UUID:ScopeAnalysis]=[:]
    private var recent:[UUID]=[]
    private var palette=ThemePalette()
    func render(_ request:ScopePlotRequest)->ScopePlotFrame? {
        dispatchPrecondition(condition:.notOnQueue(.main))
        if request.palette != palette {
            palette=request.palette;cache.removeAll();recent.removeAll()
        }
        guard let analysis=cache[request.input.id] ?? ScopeAccumulator.calculate(data:request.input.data,bitmap:request.input.image,palette:palette) else{return nil}
        cache[request.input.id]=analysis
        recent.removeAll{$0==request.input.id};recent.append(request.input.id)
        while recent.count>3 {cache.removeValue(forKey:recent.removeFirst())}
        guard let bitmap=ScopeRasterRenderer.render(analysis,mode:request.mode,size:request.size,palette:palette) else{return nil}
        return ScopePlotFrame(key:request.key,image:bitmap)
    }
}

@MainActor final class ScopeStore:ObservableObject {
    @Published private(set) var frame:ScopePlotFrame?
    @Published private(set) var failedID:UUID?
    private let queue=DispatchQueue(label:"PhotoLab.scope-raster",qos:.utility)
    private let worker=ScopeRasterWorker()
    private var configuration:ScopePlotConfiguration?
    private(set) var dragInput:ScopeInput?
    private var requested:ScopePlotRequest?
    private var inFlight:ScopePlotRequest?
    private var pending:ScopePlotRequest?
    private(set) var submittedCount=0
    var isWorking:Bool {inFlight != nil}
    func configure(_ next:ScopePlotConfiguration) {
        guard configuration != next else{return}
        configuration=next;schedule()
    }
    func setDragInput(_ input:ScopeInput?) {
        guard dragInput != input else{return}
        dragInput=input;schedule()
    }
    func deactivate() {configuration=nil;requested=nil;pending=nil}
    private func schedule() {
        guard let config=configuration,config.hasPhoto,config.mode != .none,
              let input=config.isComparing ? config.input:(dragInput ?? config.input) else {
            requested=nil;pending=nil;return
        }
        let next=ScopePlotRequest(input:input,mode:config.mode,size:config.size,palette:config.palette)
        guard requested != next else{return}
        requested=next
        if frame?.key == next.key {pending=nil;return}
        if inFlight == next {pending=nil;return}
        pending=next;start()
    }
    private func start() {
        guard inFlight==nil,let job=pending else{return}
        pending=nil;inFlight=job;submittedCount+=1
        let worker=self.worker
        queue.async { [weak self] in
            let result=worker.render(job)
            DispatchQueue.main.async { [weak self] in
                guard let self else{return}
                self.inFlight=nil
                // Keep the old plot during updates. Intermediate completed
                // live frames can be displayed; never show another mode.
                if let wanted=self.requested,wanted.mode==job.mode,wanted.palette==job.palette,self.frame?.key != wanted.key {
                    if let result {self.frame=result;if self.failedID != nil {self.failedID=nil}}
                    else if wanted==job {self.failedID=job.input.id}
                }
                self.start()
            }
        }
    }
}

struct PhotoScopePlot:View {
    let mode:PhotoScopeMode
    let input:ScopeInput?
    let hasPhoto:Bool
    @ObservedObject var store:ScopeStore
    var isComparing=false
    var body:some View {
        VStack(spacing:3) {
            GeometryReader {geo in
                let config=ScopePlotConfiguration(input:input,mode:mode,size:ScopePlotSize(geo.size),hasPhoto:hasPhoto,isComparing:isComparing,palette:UITheme.shared.palette.scopeColors)
                ZStack {
                    RoundedRectangle(cornerRadius:6).fill(UITheme.color("graph.background"))
                    if hasPhoto,let frame=store.frame,frame.key.mode==mode {
                        Image(decorative:frame.image,scale:2).resizable()
                            .accessibilityLabel(mode.rawValue+" scope")
                    } else if !hasPhoto || store.failedID==input?.id && input != nil {
                        Text(!hasPhoto ? "Drop a photo to view scopes":"Scope unavailable")
                            .font(.caption).foregroundStyle(UITheme.color("text.secondary"))
                            .padding(6).background(UITheme.color("window.card"),in:Capsule())
                    }
                }
                .onChange(of:config,initial:true){_,next in store.configure(next)}
            }
            Text(mode.detail).font(.caption2).foregroundStyle(UITheme.color("text.secondary"))
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .onDisappear {store.deactivate()}
    }
}
