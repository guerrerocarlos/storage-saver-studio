import AppKit
import ImageIO
import UniformTypeIdentifiers

@main struct ReferencePhotoTests {
    @MainActor static func main() async throws {
        precondition(LiveViewerDropTarget.route(x:0,width:800,referenceEnabled:true,optionHeld:false) == .photos)
        precondition(LiveViewerDropTarget.route(x:400,width:800,referenceEnabled:true,optionHeld:false) == .photos)
        precondition(LiveViewerDropTarget.route(x:0,width:800,referenceEnabled:true,optionHeld:true) == .reference)
        precondition(LiveViewerDropTarget.route(x:399.9,width:800,referenceEnabled:true,optionHeld:true) == .reference)
        precondition(LiveViewerDropTarget.route(x:400,width:800,referenceEnabled:true,optionHeld:true) == .photos)
        precondition(LiveViewerDropTarget.route(x:799,width:800,referenceEnabled:true,optionHeld:true) == .photos)
        precondition(LiveViewerDropTarget.route(x:0,width:800,referenceEnabled:false,optionHeld:true) == .photos)
        precondition(LiveViewerDropTarget.route(x:0,width:0,referenceEnabled:true,optionHeld:true) == .photos)
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:dir)}
        let source=dir.appendingPathComponent("reference.jpg"),second=dir.appendingPathComponent("replacement.jpg")
        let ctx=CGContext(data:nil,width:1800,height:900,bitsPerComponent:8,bytesPerRow:1800*4,
                          space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red:0.2,green:0.4,blue:0.6,alpha:1);ctx.fill(CGRect(x:0,y:0,width:1800,height:900))
        for url in [source,second] {
            let dest=CGImageDestinationCreateWithURL(url as CFURL,UTType.jpeg.identifier as CFString,1,nil)!
            CGImageDestinationAddImage(dest,ctx.makeImage()!,[kCGImagePropertyOrientation:6] as CFDictionary)
            precondition(CGImageDestinationFinalize(dest))
        }
        let decoded=ReferencePhotoDecoder.decode(source)!
        precondition(decoded.size==NSSize(width:720,height:1440),"Reference honors orientation and bounded size")
        let sourceBytes=try Data(contentsOf:source)
        let store=ReferencePhotoStore()
        let ownerA=UUID(),ownerB=UUID(),ownerC=UUID()
        var links:[UUID:PhotoReference]=[:]
        var failure:String?
        func associate(_ id:UUID,_ link:PhotoReference){links[id]=link}
        func waitForLoad() async {
            for _ in 0..<200 {
                if !store.isLoading {return}
                try? await Task.sleep(nanoseconds:20_000_000)
            }
            preconditionFailure("Reference decode timed out")
        }
        func waitForLink(_ owner:UUID) async {
            for _ in 0..<200 {
                if links[owner] != nil {return}
                try? await Task.sleep(nanoseconds:20_000_000)
            }
            preconditionFailure("Reference link timed out")
        }
        // No unowned pane can be enabled or passed to the next selected
        // photo. Only an explicit per-edition toggle can open an empty pane.
        let empty=ReferencePhotoStore()
        precondition(!empty.isVisible && !empty.canShow)
        empty.setVisible(true,for:nil)
        precondition(!empty.isVisible && empty.photo==nil)
        empty.activate(owner:ownerA,reference:nil)
        precondition(!empty.isVisible && empty.activeOwner==ownerA && !empty.canShow)
        empty.setVisible(true,for:ownerA)
        precondition(empty.isVisible)
        empty.activate(owner:nil,reference:nil)
        precondition(!empty.isVisible)
        empty.setVisible(true,for:nil)
        precondition(!empty.isVisible)
        empty.activate(owner:ownerB,reference:nil)
        precondition(!empty.isVisible)
        empty.activate(owner:ownerA,reference:nil,visible:true)
        precondition(empty.isVisible)
        empty.setVisible(false,for:ownerA)
        precondition(!empty.isVisible)
        empty.setVisible(true,for:ownerA)
        empty.activate(owner:ownerB,reference:nil)
        precondition(!empty.isVisible && empty.photo==nil)
        empty.activate(owner:ownerA,reference:nil,visible:true)
        precondition(empty.isVisible && empty.photo==nil)
        empty.setVisible(false,for:ownerB)
        precondition(empty.isVisible,"An inactive owner's toggle cannot hide the active pane")
        let invalidEmpty=dir.appendingPathComponent("invalid-empty.txt")
        try Data("not an image".utf8).write(to:invalidEmpty)
        var emptyFailure=false
        precondition(empty.load(invalidEmpty,for:ownerA,onSuccess:{_,_ in preconditionFailure("Invalid image")},onFailure:{_ in emptyFailure=true}))
        for _ in 0..<200 {
            if !empty.isLoading {break}
            try? await Task.sleep(nanoseconds:20_000_000)
        }
        precondition(emptyFailure && empty.isVisible && empty.photo==nil,"A failed empty reference drop leaves the pane open")
        store.activate(owner:ownerA,reference:nil)
        precondition(!store.canShow && !store.isVisible)
        precondition(store.setVisible(true,for:ownerA)==nil && store.isVisible && store.photo==nil)
        precondition(store.setVisible(false,for:ownerA)==nil && !store.isVisible)
        store.setVisible(true,for:ownerA)
        precondition(store.load(source,for:ownerA,onSuccess:associate,onFailure:{failure=$0}))
        precondition(store.canShow && store.isVisible && store.isLoading)
        store.setVisible(false,for:ownerA)
        // Switch before decode completes: never show A's new reference on B.
        store.activate(owner:ownerB,reference:nil)
        precondition(!store.canShow && !store.isVisible)
        await waitForLink(ownerA)
        precondition(links[ownerA]?.source==source.standardizedFileURL && links[ownerA]?.visible==false)
        precondition(store.activeOwner==ownerB && store.photo==nil && failure==nil)
        precondition(store.load(second,for:ownerB,onSuccess:associate,onFailure:{failure=$0}))
        await waitForLoad()
        precondition(store.photo?.source==second.standardizedFileURL && !store.isVisible && failure==nil,
                     "Attaching a reference must not enable its pane")
        precondition(links[ownerB]?.visible==false)
        if let link=store.setVisible(true,for:ownerB) {associate(ownerB,link)}
        store.activate(owner:ownerA,reference:links[ownerA],visible:false)
        precondition(store.photo?.source==source.standardizedFileURL && !store.isVisible)
        if let link=store.setVisible(true,for:ownerA) {associate(ownerA,link)}
        store.activate(owner:ownerB,reference:links[ownerB],visible:true)
        precondition(store.photo?.source==second.standardizedFileURL && store.isVisible)
        store.activate(owner:ownerC,reference:nil)
        precondition(!store.canShow && !store.isVisible && store.photo==nil)
        // Revisit A and reject invalid replacements without losing its link.
        store.activate(owner:ownerA,reference:links[ownerA],visible:true)
        let invalid=dir.appendingPathComponent("not-an-image.txt")
        try Data("invalid".utf8).write(to:invalid)
        precondition(store.load(invalid,for:ownerA,onSuccess:associate,onFailure:{failure=$0}))
        await waitForLoad()
        precondition(failure != nil && store.photo?.source==source.standardizedFileURL && store.isVisible)
        precondition(links[ownerA]?.source==source.standardizedFileURL && links[ownerB]?.source==second.standardizedFileURL)
        let unchanged=try Data(contentsOf:source)
        precondition(unchanged==sourceBytes)
        precondition(!store.load(dir,for:ownerA,onSuccess:associate,onFailure:{_ in preconditionFailure("Directory is not an image")}))
        // A default link and a legacy link without an explicit flag are
        // both hidden on startup, but still available for comparison.
        let defaultLink=PhotoReference(source:source)
        precondition(!defaultLink.visible)
        let legacyData=try JSONSerialization.data(withJSONObject:["source":source.absoluteString])
        let legacy=try JSONDecoder().decode(PhotoReference.self,from:legacyData)
        precondition(legacy==defaultLink)
        let hidden=ReferencePhotoStore()
        hidden.activate(owner:ownerA,reference:PhotoReference(source:legacy.source,visible:true))
        precondition(!hidden.isVisible)
        for _ in 0..<200 {
            if !hidden.isLoading {break}
            try? await Task.sleep(nanoseconds:20_000_000)
        }
        precondition(hidden.photo?.source==source && !hidden.isVisible)
        hidden.activate(owner:ownerC,reference:nil)
        precondition(!hidden.isVisible && hidden.photo==nil)
        // A new store restores the persisted link lazily.
        let reopened=ReferencePhotoStore()
        reopened.activate(owner:ownerB,reference:links[ownerB],visible:true)
        for _ in 0..<200 {
            if !reopened.isLoading {break}
            try? await Task.sleep(nanoseconds:20_000_000)
        }
        precondition(reopened.photo?.source==second.standardizedFileURL && reopened.isVisible)
        let freshEmpty=ReferencePhotoStore()
        freshEmpty.activate(owner:ownerC,reference:nil,visible:true)
        precondition(freshEmpty.isVisible && freshEmpty.photo==nil,"Manual empty pane flag restores after restart")
        print("Reference attachment stays hidden by default, explicit per-photo visibility, switch-during-load ownership and recovery verified")
    }
}
