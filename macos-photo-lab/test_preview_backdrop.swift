import AppKit

@main struct PreviewBackdropTests {
    @MainActor static func main() {
        _=NSApplication.shared
        let root=NSView(frame:CGRect(x:0,y:0,width:900,height:650))
        let window=NSWindow(contentRect:root.bounds,styleMask:[.titled],backing:.buffered,defer:false)
        window.contentView=root
        let controller=PreviewZoomController()
        let backdrop=PreviewBackdropView(frame:root.bounds)
        let view=ZoomablePreviewView(frame:CGRect(x:30,y:120,width:550,height:430))
        root.addSubview(backdrop);root.addSubview(view)
        controller.attachBackdrop(backdrop);controller.attach(view)
        let image=NSImage(size:CGSize(width:1200,height:800),flipped:false){r in
            NSColor.red.setFill();r.fill();return true
        }
        let source=UUID()
        view.update(image:image,hdr:false,reference:image,source:source)
        view.layoutSubtreeIfNeeded()
        precondition(backdrop.image==nil,"Fit should not show an overflow backdrop")
        controller.select(.multiple(4))
        precondition(backdrop.image===image)
        precondition(backdrop.imageFrame==view.convert(view.imageFrame,to:backdrop),"Overflow must align with the native preview")
        precondition(backdrop.hitTest(CGPoint(x:100,y:100))==nil,"Backdrop must not intercept panel interactions")
        let comparison=NSImage(size:image.size)
        view.update(image:comparison,hdr:false,reference:image,source:source)
        precondition(backdrop.image===comparison)
        view.frame.origin.x+=80
        view.layoutSubtreeIfNeeded()
        controller.syncBackdrop()
        precondition(backdrop.imageFrame==view.convert(view.imageFrame,to:backdrop))
        controller.select(.fit)
        precondition(backdrop.image==nil)
        controller.select(.multiple(4))
        precondition(backdrop.image===comparison)
        controller.detach(view)
        precondition(backdrop.image==nil)
        print("Native overflow alignment, fit clearing, comparison synchronization and pointer transparency verified")
    }
}
