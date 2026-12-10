import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main struct PhotoScopeTests {
    @MainActor static func main() async {
        var stats=ScopeAccumulator()
        stats.sample(red:1,green:0,blue:0,x:0)
        stats.sample(red:0,green:0,blue:1,x:1)
        stats.sample(red:0.5,green:0.5,blue:0.5,x:0.5)
        precondition(stats.sampleCount==3)
        let rLevel=ScopeAccumulator.level(1),zero=ScopeAccumulator.level(0),middle=ScopeAccumulator.level(0.5)
        precondition(stats.histogram[1][rLevel]==1 && stats.histogram[1][zero]==1 && stats.histogram[1][middle]==1)
        precondition(stats.histogram[2][zero]==2 && stats.histogram[3][rLevel]==1)
        let redLuma=ScopeAccumulator.level(0.2126),blueLuma=ScopeAccumulator.level(0.0722)
        let left=ScopeAccumulator.densityIndex(level:redLuma,column:0,width:ScopeAccumulator.waveformWidth)
        let right=ScopeAccumulator.densityIndex(level:blueLuma,column:255,width:ScopeAccumulator.waveformWidth)
        precondition(stats.waveform[left]==1 && stats.waveform[right]==1)
        precondition(stats.parade[0][ScopeAccumulator.densityIndex(level:255,column:0,width:128)]==1)
        precondition(stats.parade[2][ScopeAccumulator.densityIndex(level:255,column:127,width:128)]==1)
        let result=stats.analysis()!
        precondition(result.waveform.width==256 && result.waveform.height==256)
        precondition(result.rgbParade.width==384 && result.rgbParade.height==256)
        precondition(result.vectorscope.width==256 && result.sampleCount==3)
        let plane=result.rgbParade.dataProvider!.data! as Data
        precondition(plane[3]>0 && plane[(384-1)*4+3]>0,"Parade must preserve the bright red left and blue right traces")
        precondition(ScopePanelLayout.horizontalInset==10 && ScopePanelLayout.headerHeight==32)
        precondition(ScopePanelLayout.headerToSectionSpacing+10==ScopePanelLayout.sectionSpacing)
        precondition(ScopePanelLayout.plotHeight(available:800,visible:false)==0)
        precondition(ScopePanelLayout.plotHeight(available:800,visible:true)==216)
        precondition(ScopePanelLayout.plotHeight(available:340,visible:true)<100)
        precondition(ScopePanelLayout.plotHeight(available:800,visible:true,preferred:400)==400)
        precondition(ScopePanelLayout.plotHeight(available:800,visible:true,preferred:999)==639)
        precondition(ScopePanelLayout.plotHeight(available:340,visible:true,preferred:1)==84)
        precondition(ScopePanelLayout.plotHeight(available:340,visible:false,preferred:400)==0)

        // Actual encoded image: red left, blue right. All scopes share one decode.
        let colorSpace=CGColorSpace(name:CGColorSpace.sRGB)!
        let ctx=CGContext(data:nil,width:8,height:4,bitsPerComponent:8,bytesPerRow:32,space:colorSpace,
                          bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red:1,green:0,blue:0,alpha:1);ctx.fill(CGRect(x:0,y:0,width:4,height:4))
        ctx.setFillColor(red:0,green:0,blue:1,alpha:1);ctx.fill(CGRect(x:4,y:0,width:4,height:4))
        let png=NSMutableData()
        let destination=CGImageDestinationCreateWithData(png,UTType.png.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(destination,ctx.makeImage()!,nil)
        precondition(CGImageDestinationFinalize(destination))
        let decoded=ScopeAccumulator.calculate(data:png as Data)!
        precondition(decoded.sampleCount==32 && decoded.histogram[1][255]==16 && decoded.histogram[3][255]==16)
        let direct=ScopeAccumulator.calculate(data:Data(),bitmap:ctx.makeImage()!)!
        precondition(direct.histogram==decoded.histogram && direct.sampleCount==decoded.sampleCount)
        let waveform=decoded.waveform.dataProvider!.data! as Data
        precondition(waveform[left*4+3]>0 && waveform[right*4+3]>0)
        precondition(ScopeAccumulator.calculate(data:Data())==nil)
        let store=ScopeStore()
        let first=ScopeInput(id:UUID(),data:png as Data)
        let next=ScopeInput(id:UUID(),data:Data())
        store.setDragInput(first);precondition(store.dragInput==first)
        store.setDragInput(nil);precondition(store.dragInput==nil)
        precondition(store.displayed(input:first,hasPhoto:true)==nil)
        await store.load(first)
        precondition(store.displayed(input:next,hasPhoto:true)?.sampleCount==32)
        precondition(store.displayed(input:nil,hasPhoto:true)?.sampleCount==32)
        await store.load(next)
        precondition(store.displayed(input:next,hasPhoto:true)?.sampleCount==32)
        precondition(store.displayed(input:nil,hasPhoto:false)==nil)
        ctx.setFillColor(red:0,green:1,blue:0,alpha:1);ctx.fill(CGRect(x:0,y:0,width:8,height:4))
        let greenPNG=NSMutableData()
        let greenDestination=CGImageDestinationCreateWithData(greenPNG,UTType.png.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(greenDestination,ctx.makeImage()!,nil)
        precondition(CGImageDestinationFinalize(greenDestination))
        let updated=ScopeInput(id:UUID(),data:greenPNG as Data)
        precondition(store.displayed(input:updated,hasPhoto:true)?.histogram[1][255]==16)
        await store.load(updated)
        precondition(store.displayed(input:updated,hasPhoto:true)?.histogram[2][255]==32)
        precondition(store.displayed(input:nil,hasPhoto:true)?.histogram[2][255]==32)
        await store.load(first)
        precondition(store.displayed(input:nil,hasPhoto:true)?.histogram[1][255]==16)
        print("Histogram, spatial luma waveform, RGB parade, vectorscope, shared image decode, pinned panel sizing and uninterrupted scope updates verified")
    }
}
