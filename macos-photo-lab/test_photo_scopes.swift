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
        let invalid=ScopeInput(id:UUID(),data:Data())
        let size=ScopePlotSize(CGSize(width:340,height:160))
        func config(_ input:ScopeInput?,_ mode:PhotoScopeMode = .histogram,comparing:Bool=false)->ScopePlotConfiguration {
            .init(input:input,mode:mode,size:size,hasPhoto:input != nil,isComparing:comparing)
        }
        func idle() async {
            let deadline=Date().addingTimeInterval(5)
            while store.isWorking && Date()<deadline {try? await Task.sleep(nanoseconds:2_000_000)}
            precondition(!store.isWorking)
        }
        store.configure(config(first))
        await idle()
        precondition(store.frame?.key.inputID==first.id && store.frame?.image.width==size.width*2)
        let firstFrame=store.frame?.image
        store.configure(config(invalid))
        precondition(store.frame?.image===firstFrame,"Keep old bitmap during an update")
        await idle()
        precondition(store.failedID==invalid.id && store.frame?.image===firstFrame)
        for mode in [PhotoScopeMode.waveform,.rgbParade,.vectorscope,.histogram] {
            store.configure(config(first,mode))
            await idle()
            precondition(store.frame?.key.mode==mode && store.frame?.image.height==size.height*2)
        }
        // Rapid slider frames must never enqueue one worker operation per frame.
        let before=store.submittedCount
        let realBitmap=ctx.makeImage()!
        var final=first
        for _ in 0..<100 {
            final=ScopeInput(id:UUID(),data:Data(),image:realBitmap)
            store.setDragInput(final)
        }
        precondition(store.submittedCount==before+1 && store.isWorking)
        await idle()
        precondition(store.submittedCount==before+2 && store.frame?.key.inputID==final.id)
        // Returning to the cached base while work is in flight must not
        // allow the obsolete result to replace the restored plot.
        store.setDragInput(nil);await idle()
        precondition(store.frame?.key.inputID==first.id)
        store.setDragInput(final)
        store.setDragInput(nil)
        await idle()
        precondition(store.frame?.key.inputID==first.id)
        store.setDragInput(final)
        store.configure(config(first,comparing:true))
        await idle()
        precondition(store.frame?.key.inputID==first.id)
        store.deactivate()
        let inactiveCount=store.submittedCount
        store.setDragInput(ScopeInput(id:UUID(),data:Data(),image:realBitmap))
        precondition(store.submittedCount==inactiveCount)
        print("All four scope bitmaps are built off-main; single-flight coalescing, latest frame, comparison, failed-input fallback and inactive scopes verified")
    }
}
