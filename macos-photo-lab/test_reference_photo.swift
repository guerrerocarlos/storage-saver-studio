import AppKit
import ImageIO
import UniformTypeIdentifiers

@main struct ReferencePhotoTests {
    @MainActor static func main() async throws {
        precondition(LiveViewerDropTarget.route(x:0,width:800,referenceEnabled:true) == .reference)
        precondition(LiveViewerDropTarget.route(x:399.9,width:800,referenceEnabled:true) == .reference)
        precondition(LiveViewerDropTarget.route(x:400,width:800,referenceEnabled:true) == .photos)
        precondition(LiveViewerDropTarget.route(x:799,width:800,referenceEnabled:true) == .photos)
        precondition(LiveViewerDropTarget.route(x:0,width:800,referenceEnabled:false) == .photos)
        precondition(LiveViewerDropTarget.route(x:0,width:0,referenceEnabled:true) == .photos)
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
        var failure:String?
        func waitForLoad() async {
            for _ in 0..<200 {
                if !store.isLoading {return}
                try? await Task.sleep(nanoseconds:20_000_000)
            }
            preconditionFailure("Reference decode timed out")
        }
        precondition(!store.canShow && !store.isVisible)
        precondition(store.load(source){failure=$0})
        precondition(store.canShow && store.isVisible && store.isLoading)
        store.isVisible=false
        await waitForLoad()
        precondition(store.photo?.source==source && !store.isVisible && failure==nil)
        store.isVisible=true
        precondition(store.photo?.source==source)
        // Replacing a hidden/visible reference never changes source files.
        precondition(store.load(second){failure=$0})
        await waitForLoad()
        precondition(store.photo?.source==second && store.isVisible && failure==nil)
        let invalid=dir.appendingPathComponent("not-an-image.txt")
        try Data("invalid".utf8).write(to:invalid)
        precondition(store.load(invalid){failure=$0})
        await waitForLoad()
        precondition(failure != nil && store.photo?.source==second && store.isVisible)
        let unchanged=try Data(contentsOf:source)
        precondition(unchanged==sourceBytes)
        precondition(!store.load(dir){_ in preconditionFailure("Directory is not an image")})
        print("Reference split drop routing, bounded oriented image decode, replacement, toggle and original preservation verified")
    }
}
