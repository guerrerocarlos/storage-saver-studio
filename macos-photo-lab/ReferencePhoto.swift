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

@MainActor final class ReferencePhotoStore:ObservableObject {
    @Published private(set) var photo:ReferencePhoto?
    @Published private(set) var isLoading=false
    @Published var isVisible=false
    var canShow:Bool {photo != nil || isLoading}
    private let queue=DispatchQueue(label:"PhotoLab.reference-photo",qos:.utility)
    private let fallback:(URL)->NSImage?
    private var generation=UUID()

    init(fallback:@escaping (URL)->NSImage?={_ in nil}) {self.fallback=fallback}

    @discardableResult func load(_ url:URL,onFailure:@escaping (String)->Void)->Bool {
        guard url.isFileURL,(try? url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile)==true else{return false}
        let token=UUID()
        generation=token;isLoading=true;isVisible=true
        let fallback=self.fallback
        queue.async {[weak self] in
            let image=ReferencePhotoDecoder.decode(url) ?? fallback(url)
            DispatchQueue.main.async {
                guard let self=self,self.generation==token else{return}
                self.isLoading=false
                if let image=image {
                    self.photo=ReferencePhoto(source:url,image:image)
                } else {
                    if self.photo==nil {self.isVisible=false}
                    onFailure("Cannot open reference image: "+url.lastPathComponent)
                }
            }
        }
        return true
    }
}
