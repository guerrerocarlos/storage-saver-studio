import Foundation
import CoreGraphics

@main struct PreviewCacheTests {
    static func main() {
        let a=UUID(),b=UUID()
        var cache=PreviewCache<Int>()
        func render(_ key:Int,_ marker:UInt8)->PreviewCache<Int>.Render {
            .init(key:key,data:Data([marker]),sizes:["jpeg_sdr":100],format:"jpeg_sdr",originalBytes:200,
                developmentMS:20,developmentCached:false,previewMS:30,encodeMS:10)
        }
        precondition(cache.matching(a,key:1)==nil)
        cache.storeOriginal(.init(data:Data([9]),width:6000,height:4000),for:a)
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
        cropped.comparison = .init(data:Data([8]))
        cache.store(cropped,for:a)
        precondition(cache.matching(a,key:2)?.comparison?.data==Data([8]))
        precondition(cache.latest(b)?.comparison==nil)
        precondition(cache.matching(a,key:1)==nil)
        precondition(cache.matching(a,key:2)?.data==Data([3]))
        precondition(cache.original(a)?.data==Data([9]))
        precondition(cache.original(b)==nil)
        let context=CGContext(data:nil,width:2,height:2,bitsPerComponent:8,bytesPerRow:8,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        let bitmap=context.makeImage()!
        var direct=render(3,3);direct.data=Data();direct.display=bitmap;direct.sdrDisplay=bitmap
        let pending=UUID()
        cache.store(direct,for:pending)
        precondition(cache.latest(pending)?.display != nil && cache.matching(pending,key:3)==nil)
        direct.data=Data([5]);cache.store(direct,for:pending)
        for _ in 0..<3 {cache.store(direct,for:UUID())}
        precondition(cache.matching(pending,key:3)?.data==Data([5]) && cache.latest(pending)?.display==nil)
        print("Per-photo cache reuse, edit invalidation, original preservation and source isolation verified")
    }
}
