import Foundation

/// One latest completed preview per photo, with a separate immutable neutral
/// comparison proxy. Only the encoded bytes are retained for inactive photos.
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
        let data:Data
        let sizes:[String:Int64]
        let format:String
        let originalBytes:Int64
        let developmentMS:Int?
        let developmentCached:Bool
        let previewMS:Int?
        let encodeMS:Int?
        var comparison:Comparison?=nil
    }
    private var originals:[UUID:Original]=[:]
    private var renders:[UUID:Render]=[:]
    func original(_ id:UUID)->Original? {originals[id]}
    func latest(_ id:UUID)->Render? {renders[id]}
    func matching(_ id:UUID,key:Key)->Render? {
        guard let render=renders[id],render.key==key else{return nil}
        return render
    }
    mutating func remove(_ id:UUID) {originals.removeValue(forKey:id);renders.removeValue(forKey:id)}
    mutating func storeOriginal(_ original:Original,for id:UUID) {originals[id]=original}
    mutating func store(_ render:Render,for id:UUID) {renders[id]=render}
}
