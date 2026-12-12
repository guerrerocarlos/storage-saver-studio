import Foundation
import CoreGraphics

@main struct PreviewCacheTests {
    static func main() {
        let a=UUID(),b=UUID()
        let context=CGContext(data:nil,width:2,height:2,bitsPerComponent:8,bytesPerRow:8,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        let bitmap=context.makeImage()!
        var cache=PreviewCache<Int>()
        func render(_ key:Int,_ marker:UInt8)->PreviewCache<Int>.Render {
            .init(key:key,data:Data([marker]),sizes:["jpeg_sdr":100],format:"jpeg_sdr",originalBytes:200,
                developmentMS:20,developmentCached:false,previewMS:30,encodeMS:10)
        }
        precondition(cache.matching(a,key:1)==nil)
        cache.storeOriginal(.init(image:bitmap,width:6000,height:4000),for:a)
        cache.store(render(1,1),for:a)
        cache.store(render(2,2),for:b)
        for _ in 0..<10 {
            precondition(cache.matching(a,key:1)?.id != cache.matching(a,key:1)?.encodedID)
            precondition(cache.matching(a,key:1)?.data==Data([1]))
            precondition(cache.matching(b,key:2)?.data==Data([2]))
        }
        precondition(cache.matching(a,key:2)==nil)
        precondition(cache.latest(a)?.data==Data([1]))
        var cropped=render(2,3)
        cropped.comparison = .init(image:bitmap)
        cache.store(cropped,for:a)
        precondition(cache.matching(a,key:2)?.comparison?.image === bitmap)
        precondition(cache.latest(b)?.comparison==nil)
        precondition(cache.matching(a,key:1)==nil)
        precondition(cache.matching(a,key:2)?.data==Data([3]))
        precondition(cache.original(a)?.image === bitmap)
        precondition(cache.original(b)==nil)
        var direct=render(3,3);direct.data=Data();direct.display=bitmap;direct.sdrDisplay=bitmap
        let cost=bitmap.bytesPerRow*bitmap.height
        precondition(direct.byteCost==cost && cropped.byteCost==cost+1)
        direct.sdrDisplay=context.makeImage()!
        precondition(direct.byteCost==2*cost)
        let pending=UUID()
        cache.store(direct,for:pending)
        precondition(cache.latest(pending)?.display != nil && cache.matching(pending,key:3)==nil)
        direct.data=Data([5]);cache.store(direct,for:pending)
        for _ in 0..<3 {cache.store(direct,for:UUID())}
        precondition(cache.matching(pending,key:3)?.data==Data([5]) && cache.latest(pending)?.display==nil)
        var bounded=PreviewCache<Int>(maxBytes:2*cost,maxPhotos:3)
        bounded.pin(a)
        bounded.storeOriginal(.init(image:bitmap,width:2,height:2),for:a)
        bounded.store(render(1,1),for:b)
        let c=UUID()
        bounded.storeOriginal(.init(image:bitmap,width:2,height:2),for:c)
        precondition(bounded.residentPhotos==2 && bounded.residentBytes==2*cost && bounded.original(a) != nil && bounded.latest(b)==nil)
        var miniature=ThumbnailResidencyBudget(limit:10)
        miniature.touch(a);miniature.touch(b);miniature.touch(c)
        precondition(miniature.evictions(costs:[a:5,b:5,c:5],protected:[a])==[b])
        // Selection imagery is owned by the highlighted photo and improves
        // monotonically, even while a prior RAW load is still completing.
        var selecting=PhotoSwitchPreview<String>(owner:a)
        precondition(selecting.image==nil)
        precondition(selecting.offer("embedded",quality:.embedded,owner:a))
        precondition(selecting.offer("thumbnail",quality:.editedThumbnail,owner:a))
        precondition(!selecting.offer("late original",quality:.developedOriginal,owner:a))
        precondition(!selecting.offer("wrong photo",quality:.completedRender,owner:b))
        precondition(selecting.image=="thumbnail")
        precondition(selecting.offer("full cached render",quality:.completedRender,owner:a))
        selecting=PhotoSwitchPreview(owner:b)
        precondition(selecting.image==nil && !selecting.offer("late A",quality:.completedRender,owner:a))
        precondition(selecting.offer("B thumbnail",quality:.originalThumbnail,owner:b))
        precondition(selecting.offer("B developed original",quality:.developedOriginal,owner:b))
        precondition(selecting.image=="B developed original")
        print("Provisional photo ownership, immediate thumbnail preference and stale/lower quality rejection verified")
        print("Bounded miniature and full preview cache budgets verified")
        print("Per-photo cache reuse, edit invalidation, original preservation and source isolation verified")
    }
}
