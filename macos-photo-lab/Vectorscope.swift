import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

/// Identity comes from the in-memory preview cache, not a hash of large image data.
struct VectorscopeInput:Equatable {
    let id:UUID
    let data:Data
    static func ==(lhs:Self,rhs:Self)->Bool {lhs.id==rhs.id}
}

/// Display-referred Rec.709 chroma (sRGB primaries), derived from the encoded
/// preview's SDR rendition. Chroma axes are independent of screen HDR mode.
struct VectorscopeHistogram {
    static let extent=0.65
    let resolution:Int
    private(set) var counts:[Int]
    private(set) var sampleCount=0

    init(resolution:Int=256) {
        self.resolution=max(2,resolution)
        counts=Array(repeating:0,count:self.resolution*self.resolution)
    }

    static func chroma(red:Double,green:Double,blue:Double)->CGPoint {
        let y=0.2126*red+0.7152*green+0.0722*blue
        return CGPoint(x:(blue-y)/1.8556,y:(red-y)/1.5748)
    }

    func bin(red:Double,green:Double,blue:Double)->Int {
        let chroma=Self.chroma(red:red,green:green,blue:blue)
        let n=Double(resolution-1)
        let x=max(0,min(resolution-1,Int(((chroma.x/Self.extent+1)*n/2).rounded())))
        let y=max(0,min(resolution-1,Int(((1-chroma.y/Self.extent)*n/2).rounded())))
        return y*resolution+x
    }

    mutating func sample(red:Double,green:Double,blue:Double) {
        counts[bin(red:red,green:green,blue:blue)]+=1
        sampleCount+=1
    }

    struct Plot:@unchecked Sendable {
        let image:CGImage
        let sampleCount:Int
    }

    func plot()->Plot? {
        guard let peak=counts.max(),peak>0,
              let colorSpace=CGColorSpace(name:CGColorSpace.sRGB) else{return nil}
        let n=resolution,normalizer=log1p(Double(peak))
        var bytes=[UInt8](repeating:0,count:n*n*4)
        for i in counts.indices where counts[i]>0 {
            let cb=(2*Double(i%n)/Double(n-1)-1)*Self.extent
            let cr=(1-2*Double(i/n)/Double(n-1))*Self.extent
            // Colorize with a fixed display luminance, leaving neutral
            // chroma visibly near-white at the center of the scope.
            let r=0.70+1.5748*cr,b=0.70+1.8556*cb
            let g=(0.70-0.2126*r-0.0722*b)/0.7152
            let alpha=0.20+0.80*sqrt(log1p(Double(counts[i]))/normalizer)
            for (channel,value) in [r,g,b].enumerated() {
                bytes[i*4+channel]=UInt8((255*alpha*max(0,min(1,value))).rounded())
            }
            bytes[i*4+3]=UInt8((255*alpha).rounded())
        }
        guard let provider=CGDataProvider(data:Data(bytes) as CFData),
              let image=CGImage(width:n,height:n,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:n*4,
                                space:colorSpace,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),
                                provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent) else{return nil}
        return Plot(image:image,sampleCount:sampleCount)
    }

    /// Bound decoding and histogram cost even for very large input previews.
    static func calculate(data:Data)->Plot? {
        guard let source=CGImageSourceCreateWithData(data as CFData,nil),
              let image=CGImageSourceCreateThumbnailAtIndex(source,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceThumbnailMaxPixelSize:512,
                kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceShouldCacheImmediately:true
              ] as CFDictionary),
              let space=CGColorSpace(name:CGColorSpace.sRGB) else{return nil}
        let w=image.width,h=image.height
        guard w>0,h>0 else{return nil}
        var pixels=[UInt8](repeating:0,count:w*h*4)
        let decoded=pixels.withUnsafeMutableBytes{raw -> Bool in
            guard let ctx=CGContext(data:raw.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                                    space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue |
                                        CGBitmapInfo.byteOrder32Big.rawValue) else{return false}
            ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h));return true
        }
        guard decoded else{return nil}
        var histogram=Self()
        for i in stride(from:0,to:pixels.count,by:4) {
            if i%16384==0 && Task.isCancelled {return nil}
            let alpha=Double(pixels[i+3])
            if alpha>0 {
                histogram.sample(red:Double(pixels[i])/alpha,green:Double(pixels[i+1])/alpha,blue:Double(pixels[i+2])/alpha)
            }
        }
        return histogram.plot()
    }
}

struct VectorscopeView:View {
    let input:VectorscopeInput?
    let showingOriginal:Bool
    @State private var cached:[UUID:VectorscopeHistogram.Plot]=[:]
    @State private var recent:[UUID]=[]
    @State private var failedID:UUID?

    private var plot:VectorscopeHistogram.Plot? {input.flatMap{cached[$0.id]}}
    private let targets:[(label:String,r:Double,g:Double,b:Double)]=[
        ("R",1,0,0),("Y",1,1,0),("G",0,1,0),("C",0,1,1),("B",0,0,1),("M",1,0,1)
    ]

    var body:some View {
        VStack(spacing:7) {
            HStack {
                Text("VECTORSCOPE · REC.709").font(.caption2.weight(.semibold))
                Spacer()
                Text(showingOriginal ? "Original":"Edited preview").font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal,6)
            ZStack {
                RoundedRectangle(cornerRadius:8).fill(Color.black.opacity(0.35))
                Canvas {ctx,size in
                    let side=max(1,min(size.width,size.height)-42)
                    let frame=CGRect(x:(size.width-side)/2,y:(size.height-side)/2,width:side,height:side)
                    let center=CGPoint(x:frame.midX,y:frame.midY)
                    let scale=side/(2*VectorscopeHistogram.extent)
                    func point(_ cb:Double,_ cr:Double)->CGPoint {
                        CGPoint(x:center.x+cb*scale,y:center.y-cr*scale)
                    }
                    for level in [0.15,0.30,0.45,0.60] {
                        let radius=level*scale
                        ctx.stroke(Path(ellipseIn:CGRect(x:center.x-radius,y:center.y-radius,width:radius*2,height:radius*2)),
                                   with:.color(.white.opacity(level==0.60 ? 0.25:0.11)),lineWidth:1)
                    }
                    var axes=Path()
                    axes.move(to:point(-0.60,0));axes.addLine(to:point(0.60,0))
                    axes.move(to:point(0,-0.60));axes.addLine(to:point(0,0.60))
                    ctx.stroke(axes,with:.color(.white.opacity(0.20)),style:StrokeStyle(lineWidth:1,dash:[3,4]))
                    if let plot=plot {
                        ctx.draw(Image(decorative:plot.image,scale:1).interpolation(.none),in:frame)
                    }
                    for target in targets {
                        let chroma=VectorscopeHistogram.chroma(red:target.r,green:target.g,blue:target.b)
                        let position=point(chroma.x*0.75,chroma.y*0.75)
                        let color=Color(red:target.r*0.8+0.2,green:target.g*0.8+0.2,blue:target.b*0.8+0.2)
                        ctx.stroke(Path(CGRect(x:position.x-4,y:position.y-4,width:8,height:8)),with:.color(color.opacity(0.85)),lineWidth:1)
                        let label=point(chroma.x*0.96,chroma.y*0.96)
                        ctx.draw(Text(target.label).font(.caption2.weight(.semibold)).foregroundStyle(color),at:label)
                    }
                    ctx.fill(Path(ellipseIn:CGRect(x:center.x-2,y:center.y-2,width:4,height:4)),with:.color(.white.opacity(0.7)))
                }.accessibilityLabel("Vectorscope: color hue and saturation distribution")
                if plot==nil {
                    Text(input==nil ? "Drop a photo to view its color distribution":(input?.id==failedID ? "Scope unavailable for this preview":"Analyzing preview…"))
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(8).background(.regularMaterial,in:Capsule())
                }
            }
            Text("Center = neutral · farther out = more saturation · 75% color targets")
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(5)
        .task(id:input?.id) {
            guard let input=input,cached[input.id]==nil else{return}
            let task=Task.detached(priority:.utility){VectorscopeHistogram.calculate(data:input.data)}
            let result=await withTaskCancellationHandler(operation:{await task.value},onCancel:{task.cancel()})
            guard !Task.isCancelled else{return}
            guard let result=result else{failedID=input.id;return}
            failedID=nil
            cached[input.id]=result;recent.append(input.id)
            while recent.count>2 {cached.removeValue(forKey:recent.removeFirst())}
        }
    }
}
