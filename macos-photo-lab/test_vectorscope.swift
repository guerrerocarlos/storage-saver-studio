import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main struct VectorscopeTests {
    static func main() {
        let gray=VectorscopeHistogram.chroma(red:0.5,green:0.5,blue:0.5)
        precondition(abs(gray.x)<1e-10 && abs(gray.y)<1e-10)
        let red=VectorscopeHistogram.chroma(red:1,green:0,blue:0)
        let blue=VectorscopeHistogram.chroma(red:0,green:0,blue:1)
        let green=VectorscopeHistogram.chroma(red:0,green:1,blue:0)
        let magenta=VectorscopeHistogram.chroma(red:1,green:0,blue:1)
        precondition(red.x<0 && abs(red.y-0.5)<1e-10)
        precondition(abs(blue.x-0.5)<1e-10 && blue.y<0)
        precondition(abs(green.x+magenta.x)<1e-10 && abs(green.y+magenta.y)<1e-10)
        var histogram=VectorscopeHistogram(resolution:64)
        histogram.sample(red:0.5,green:0.5,blue:0.5)
        histogram.sample(red:1,green:0,blue:0)
        histogram.sample(red:1,green:0,blue:0)
        precondition(histogram.sampleCount==3)
        precondition(histogram.counts[histogram.bin(red:1,green:0,blue:0)]==2)
        precondition(histogram.counts[histogram.bin(red:0.5,green:0.5,blue:0.5)]==1)
        precondition(histogram.plot()?.image.width==64)
        let colorSpace=CGColorSpace(name:CGColorSpace.sRGB)!
        let ctx=CGContext(data:nil,width:4,height:4,bitsPerComponent:8,bytesPerRow:16,space:colorSpace,
                          bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red:1,green:0,blue:0,alpha:1);ctx.fill(CGRect(x:0,y:0,width:4,height:4))
        let data=NSMutableData()
        let destination=CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(destination,ctx.makeImage()!,nil)
        precondition(CGImageDestinationFinalize(destination))
        let plot=VectorscopeHistogram.calculate(data:data as Data)
        precondition(plot?.sampleCount==16 && plot?.image.width==256)
        let output=plot!.image.dataProvider!.data! as Data
        let redBin=VectorscopeHistogram().bin(red:1,green:0,blue:0)
        let neutralBin=VectorscopeHistogram().bin(red:0.5,green:0.5,blue:0.5)
        precondition(output[redBin*4+3]>0 && output[neutralBin*4+3]==0,
                     "Decoded red pixels must populate the red chroma target, not the neutral axis")
        precondition(VectorscopeHistogram.calculate(data:Data())==nil)
        print("Rec.709 chroma positions, density, encoded-preview decode and empty-input handling verified")
    }
}
