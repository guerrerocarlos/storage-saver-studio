import Foundation
import CoreGraphics

/// One latest completed preview per photo, with a separate immutable neutral
/// comparison proxy. Keep a bounded set of recent uncompressed display frames;
/// older completed entries retain only their encoded proxy.
struct PreviewCache<Key:Equatable> {
    struct Original {
        let id=UUID()
        let data:Data
        let width:Int
        let height:Int
    }
    struct Comparison {
        let id=UUID()
        let data:Data
    }
    struct Render {
        let id=UUID()
        let key:Key
        var data:Data
        var sizes:[String:Int64]
        var format:String
        let originalBytes:Int64
        let developmentMS:Int?
        let developmentCached:Bool
        let previewMS:Int?
        var encodeMS:Int?
        var comparison:Comparison?=nil
        let encodedID=UUID()
        var display:CGImage?=nil
        var sdrDisplay:CGImage?=nil
        var byteCost:Int {data.count+(display.map{$0.bytesPerRow*$0.height} ?? 0)+(sdrDisplay.map{$0.bytesPerRow*$0.height} ?? 0)}
    }
    private var originals:[UUID:Original]=[:]
    private var renders:[UUID:Render]=[:]
    func original(_ id:UUID)->Original? {originals[id]}
    func latest(_ id:UUID)->Render? {renders[id]}
    func matching(_ id:UUID,key:Key)->Render? {
        guard let render=renders[id],render.key==key,!render.data.isEmpty else{return nil}
        return render
    }
    mutating func remove(_ id:UUID) {originals.removeValue(forKey:id);renders.removeValue(forKey:id);recentDisplays.removeAll{$0==id}}
    mutating func storeOriginal(_ original:Original,for id:UUID) {originals[id]=original}
    private var recentDisplays:[UUID]=[]
    mutating func store(_ render:Render,for id:UUID) {
        renders[id]=render
        recentDisplays.removeAll{$0==id}
        if render.display != nil {recentDisplays.append(id)}
        while recentDisplays.count>3 {
            let old=recentDisplays.removeFirst()
            if renders[old]?.data.isEmpty == true {renders.removeValue(forKey:old)}
            else {renders[old]?.display=nil;renders[old]?.sdrDisplay=nil}
        }
    }
}
