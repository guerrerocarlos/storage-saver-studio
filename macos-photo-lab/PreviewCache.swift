import Foundation
import CoreGraphics

/// One latest completed preview per photo, with a separate immutable neutral
/// comparison proxy. Keep a bounded set of recent uncompressed display frames;
/// older completed entries retain only their encoded proxy.
struct PreviewCache<Key:Equatable> {
    struct Original {
        let id=UUID()
        let image:CGImage
        var byteCost:Int {image.bytesPerRow*image.height}
        let width:Int
        let height:Int
    }
    struct Comparison {
        let id=UUID()
        let image:CGImage
        var byteCost:Int {image.bytesPerRow*image.height}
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
        var byteCost:Int {
            var bytes=data.count + (comparison?.byteCost ?? 0)
            if let display {bytes+=display.bytesPerRow*display.height}
            if let sdrDisplay,sdrDisplay !== display {bytes+=sdrDisplay.bytesPerRow*sdrDisplay.height}
            return bytes
        }
    }
    private let maxBytes:Int
    private let maxPhotos:Int
    init(maxBytes:Int=96*1024*1024,maxPhotos:Int=8) {self.maxBytes=maxBytes;self.maxPhotos=maxPhotos}
    private var pinned:UUID?
    private var recent:[UUID]=[]
    mutating func pin(_ id:UUID?) {
        pinned=id
        if let id=id {touch(id)}
        prune()
    }
    private mutating func touch(_ id:UUID) {recent.removeAll{$0==id};recent.append(id)}
    var residentPhotos:Int {Set(originals.keys).union(renders.keys).count}
    var residentBytes:Int {
        originals.values.reduce(0){$0+$1.byteCost} +
            renders.values.reduce(0){$0+$1.byteCost}
    }
    private mutating func prune() {
        while (residentPhotos>maxPhotos || residentBytes>maxBytes),
              let candidate=recent.first(where:{$0 != pinned && (originals[$0] != nil || renders[$0] != nil)}) {
            remove(candidate)
        }
    }
    private var originals:[UUID:Original]=[:]
    private var renders:[UUID:Render]=[:]
    func original(_ id:UUID)->Original? {originals[id]}
    func latest(_ id:UUID)->Render? {renders[id]}
    func matching(_ id:UUID,key:Key)->Render? {
        guard let render=renders[id],render.key==key,!render.data.isEmpty else{return nil}
        return render
    }
    mutating func remove(_ id:UUID) {originals.removeValue(forKey:id);renders.removeValue(forKey:id);recentDisplays.removeAll{$0==id};recent.removeAll{$0==id}}
    mutating func storeOriginal(_ original:Original,for id:UUID) {originals[id]=original;touch(id);prune()}
    private var recentDisplays:[UUID]=[]
    mutating func store(_ render:Render,for id:UUID) {
        renders[id]=render
        touch(id)
        recentDisplays.removeAll{$0==id}
        if render.display != nil {recentDisplays.append(id)}
        while recentDisplays.count>3 {
            guard let i=recentDisplays.firstIndex(where:{$0 != pinned}) else{break}
            let old=recentDisplays.remove(at:i)
            if renders[old]?.data.isEmpty == true {renders.removeValue(forKey:old)}
            else {renders[old]?.display=nil;renders[old]?.sdrDisplay=nil}
        }
        prune()
    }
}

/// Resident decoded miniature budget. Protect the active/nearby IDs;
/// evict older offscreen images while keeping per-photo metadata.
struct ThumbnailResidencyBudget {
    let limit:Int
    private var recent:[UUID]=[]
    init(limit:Int=48*1024*1024) {self.limit=limit}
    mutating func touch(_ id:UUID) {recent.removeAll{$0==id};recent.append(id)}
    mutating func remove(_ id:UUID) {recent.removeAll{$0==id}}
    mutating func evictions(costs:[UUID:Int],protected:Set<UUID>)->[UUID] {
        recent=recent.filter{costs[$0] != nil}
        let known=Set(recent)
        let ordered=costs.keys.filter{!known.contains($0)}+recent
        var total=costs.values.reduce(0,+),removed:[UUID]=[]
        for id in ordered where total>limit && !protected.contains(id) {
            total-=costs[id] ?? 0;removed.append(id)
        }
        for id in removed {remove(id)}
        return removed
    }
}

/// Temporary, display-only photo-switch imagery. Lower-quality or late
/// completions cannot displace a better image for the selected photo.
enum SwitchPreviewQuality:Int, Comparable {
    case embedded=1, originalThumbnail, developedOriginal, exportedThumbnail, editedThumbnail, completedRender
    static func <(lhs:Self,rhs:Self)->Bool {lhs.rawValue<rhs.rawValue}
}
struct PhotoSwitchPreview<Image> {
    let owner:UUID
    private(set) var image:Image?
    private(set) var quality:SwitchPreviewQuality?

    @discardableResult mutating func offer(_ image:Image,quality:SwitchPreviewQuality,owner:UUID)->Bool {
        guard owner==self.owner,self.quality.map({quality>$0}) ?? true else{return false}
        self.image=image;self.quality=quality
        return true
    }
}
