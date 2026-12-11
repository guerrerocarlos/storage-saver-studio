import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

/// Identity comes from the in-memory preview cache, not a hash of large image data.
struct ScopeInput:Equatable {
    let id:UUID
    let data:Data
    var image:CGImage?=nil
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

    func plot(neutral: (Double,Double,Double) = (0.70,0.70,0.70))->Plot? {
        guard let peak=counts.max(),peak>0,
              let colorSpace=CGColorSpace(name:CGColorSpace.sRGB) else{return nil}
        let n=resolution,normalizer=log1p(Double(peak))
        var bytes=[UInt8](repeating:0,count:n*n*4)
        for i in counts.indices where counts[i]>0 {
            let cb=(2*Double(i%n)/Double(n-1)-1)*Self.extent
            let cr=(1-2*Double(i/n)/Double(n-1))*Self.extent
            // Colorize with a fixed display luminance, leaving neutral
            // chroma visibly near-white at the center of the scope.
            let redOffset=1.5748*cr,blueOffset=1.8556*cb
            let r=neutral.0+redOffset,b=neutral.2+blueOffset
            let g=neutral.1-(0.2126*redOffset+0.0722*blueOffset)/0.7152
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
        guard let pixels=ScopePixels.decode(data:data) else{return nil}
        var histogram=Self()
        for i in stride(from:0,to:pixels.rgba.count,by:4) {
            if i%16384==0 && Task.isCancelled {return nil}
            let alpha=Double(pixels.rgba[i+3])
            if alpha>0 {
                histogram.sample(red:Double(pixels.rgba[i])/alpha,green:Double(pixels.rgba[i+1])/alpha,blue:Double(pixels.rgba[i+2])/alpha)
            }
        }
        return histogram.plot()
    }
}

/// One bounded sRGB decode shared by all scopes. It uses the SDR rendition
/// of the selected encoded preview, independent from the display HDR toggle.
struct ScopePixels {
    let width:Int
    let height:Int
    let rgba:[UInt8]

    static func decode(data:Data)->Self? {
        guard let source=CGImageSourceCreateWithData(data as CFData,nil),
              let image=CGImageSourceCreateThumbnailAtIndex(source,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceThumbnailMaxPixelSize:512,
                kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceShouldCacheImmediately:true
              ] as CFDictionary) else{return nil}
        return decode(image:image)
    }
    static func decode(image:CGImage)->Self? {
        guard let space=CGColorSpace(name:CGColorSpace.sRGB) else{return nil}
        let scale=min(1.0,512.0/Double(max(image.width,image.height)))
        let w=max(1,Int(Double(image.width)*scale)),h=max(1,Int(Double(image.height)*scale))
        guard w>0,h>0 else{return nil}
        var pixels=[UInt8](repeating:0,count:w*h*4)
        let decoded=pixels.withUnsafeMutableBytes{raw -> Bool in
            guard let ctx=CGContext(data:raw.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                                    space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue |
                                        CGBitmapInfo.byteOrder32Big.rawValue) else{return false}
            ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h));return true
        }
        return decoded ? Self(width:w,height:h,rgba:pixels):nil
    }
}
