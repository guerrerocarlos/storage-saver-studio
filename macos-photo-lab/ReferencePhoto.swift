import AppKit
import ImageIO
import SwiftUI

enum LiveViewerDropTarget:Equatable {
    case reference,photos
    static func route(x:CGFloat,width:CGFloat,referenceEnabled:Bool)->Self {
        referenceEnabled && width>0 && x<width/2 ? .reference:.photos
    }
}

/// Reference images are display-only. They never enter the filmstrip or
/// change active photo settings, exported-file identity or rendering workers.
struct ReferencePhoto {
    let source:URL
    let image:NSImage
}
enum ReferencePhotoDecoder {
    static let maxPixelSize=1440
    static func decode(_ url:URL)->NSImage? {
        guard let source=CGImageSourceCreateWithURL(url as CFURL,nil),
              let image=CGImageSourceCreateThumbnailAtIndex(source,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceThumbnailMaxPixelSize:maxPixelSize,
                kCGImageSourceShouldCacheImmediately:true
              ] as CFDictionary) else{return nil}
        return NSImage(cgImage:image,size:NSSize(width:image.width,height:image.height))
    }
}

/// Only the active edition is presented. Decodes are keyed by the receiving
/// edition, so a reference dropped just before switching still belongs to the
/// photo under the pointer at drop time.
@MainActor final class ReferencePhotoStore:ObservableObject {
    @Published private(set) var activeOwner:UUID?
    @Published private(set) var photo:ReferencePhoto?
    @Published private(set) var isLoading=false
    @Published private(set) var isVisible=false
    var canShow:Bool {photo != nil || isLoading}
    private var activeLink:PhotoReference?
    // Empty panes are a session-only per-edition preference. Once a
    // reference is attached, visibility lives on its persisted source link.
    private var emptyVisibleOwners=Set<UUID>()
    private var emptyWindowVisible=false
    private let queue=DispatchQueue(label:"PhotoLab.reference-photo",qos:.utility)
    private let fallback:(URL)->NSImage?
    private struct Pending {
        let token:UUID
        var visible:Bool
    }
    private var pending:[UUID:Pending]=[:]
    // Keep a few decoded reference proxies for instant revisits, not an
    // unbounded collection of full-size reference images.
    private var cache:[URL:ReferencePhoto]=[:]
    private var cacheOrder:[URL]=[]
    private static let cacheLimit=4

    init(fallback:@escaping (URL)->NSImage?={_ in nil}) {self.fallback=fallback}

    private func cached(_ source:URL)->ReferencePhoto? {
        guard let result=cache[source] else{return nil}
        cacheOrder.removeAll{$0==source};cacheOrder.append(source)
        return result
    }
    private func remember(_ result:ReferencePhoto) {
        cache[result.source]=result
        cacheOrder.removeAll{$0==result.source};cacheOrder.append(result.source)
        while cacheOrder.count>Self.cacheLimit {cache.removeValue(forKey:cacheOrder.removeFirst())}
    }
    func activate(owner:UUID?,reference:PhotoReference?) {
        guard activeOwner != owner || activeLink != reference else{return}
        let inheritEmptyPane=activeOwner==nil && emptyWindowVisible
        activeOwner=owner;activeLink=reference
        photo=reference.flatMap{cached($0.source)}
        if let owner=owner {
            if reference != nil {emptyVisibleOwners.remove(owner)}
            else if inheritEmptyPane {emptyVisibleOwners.insert(owner)}
            isVisible=reference?.visible ?? emptyVisibleOwners.contains(owner)
        } else {isVisible=emptyWindowVisible}
        isLoading=false
        guard let owner=owner else{return}
        if let request=pending[owner] {
            isLoading=true;isVisible=request.visible
        } else if let reference=reference,photo==nil {
            decode(owner:owner,source:reference.source,visible:reference.visible,onSuccess:{_,_ in},onFailure:{_ in})
        }
    }

    /// Opening an empty pane is valid even before an image is attached.
    /// Persist visibility on a real link; otherwise keep it per edition
    /// for the session, including while a dropped reference is decoding.
    @discardableResult func setVisible(_ visible:Bool,for owner:UUID?)->PhotoReference? {
        guard owner==activeOwner else{return nil}
        isVisible=visible
        guard let owner=owner else {emptyWindowVisible=visible;return nil}
        if var current=pending[owner] {current.visible=visible;pending[owner]=current}
        if activeLink != nil {
            activeLink?.visible=visible;emptyVisibleOwners.remove(owner)
        } else if visible {emptyVisibleOwners.insert(owner)}
        else {emptyVisibleOwners.remove(owner)}
        return activeLink
    }

    @discardableResult func load(_ url:URL,for owner:UUID,onSuccess:@escaping(UUID,PhotoReference)->Void,
                                 onFailure:@escaping(String)->Void)->Bool {
        guard owner==activeOwner,url.isFileURL,
              (try? url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile)==true else{return false}
        decode(owner:owner,source:url.standardizedFileURL,visible:true,onSuccess:onSuccess,onFailure:onFailure)
        return true
    }

    private func decode(owner:UUID,source:URL,visible:Bool,onSuccess:@escaping(UUID,PhotoReference)->Void,
                        onFailure:@escaping(String)->Void) {
        let token=UUID()
        pending[owner]=Pending(token:token,visible:visible)
        if activeOwner==owner {isLoading=true;isVisible=visible}
        let fallback=self.fallback
        queue.async {[weak self] in
            let image=ReferencePhotoDecoder.decode(source) ?? fallback(source)
            DispatchQueue.main.async {
                guard let self=self,let request=self.pending[owner],request.token==token else{return}
                self.pending.removeValue(forKey:owner)
                if let image=image {
                    let result=ReferencePhoto(source:source,image:image)
                    let link=PhotoReference(source:source,visible:request.visible)
                    self.remember(result)
                    self.emptyVisibleOwners.remove(owner)
                    if self.activeOwner==owner {
                        self.activeLink=link;self.photo=result
                        self.isVisible=request.visible;self.isLoading=false
                    }
                    onSuccess(owner,link)
                } else if self.activeOwner==owner {
                    self.isLoading=false
                    // A failed replacement leaves the previous link intact.
                    if self.photo?.source != self.activeLink?.source {
                        self.photo=self.activeLink.flatMap{self.cached($0.source)}
                    }
                    self.isVisible=self.activeLink?.visible ?? request.visible
                    if self.activeLink==nil && self.isVisible {self.emptyVisibleOwners.insert(owner)}
                    onFailure("Cannot open reference image: "+source.lastPathComponent)
                }
            }
        }
    }
}
