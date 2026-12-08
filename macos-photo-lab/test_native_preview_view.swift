import AppKit

@main struct NativePreviewViewTests {
    @MainActor static func main() {
        _=NSApplication.shared
        let root=NSView(frame:CGRect(x:0,y:0,width:900,height:650))
        let window=NSWindow(contentRect:root.bounds,styleMask:[.titled],backing:.buffered,defer:false)
        window.contentView=root
        let controller=PreviewZoomController()
        let view=ZoomablePreviewView(frame:CGRect(x:30,y:120,width:550,height:430))
        root.addSubview(view)
        controller.attach(view)
        let image=NSImage(size:CGSize(width:1200,height:800),flipped:false){r in
            NSColor.red.setFill();r.fill();return true
        }
        let source=UUID()
        view.update(image:image,hdr:false,reference:image,source:source)
        view.layoutSubtreeIfNeeded()
        precondition(!view.hasOverflow)
        controller.select(.multiple(4))
        precondition(view.hasOverflow)
        precondition(view.layer?.masksToBounds==true,"Zoomed image must remain inside the viewer")
        precondition(view.displayImage===image)
        let frame=view.imageFrame
        view.update(image:image,hdr:true,reference:image,source:source)
        precondition(view.displayHDR && view.imageFrame==frame)
        let comparison=NSImage(size:image.size)
        view.update(image:comparison,hdr:false,reference:image,source:source)
        precondition(!view.displayHDR)
        precondition(view.displayImage===comparison && view.imageFrame==frame,"Original comparison must preserve zoom")
        controller.select(.fit)
        precondition(!view.hasOverflow)
        controller.detach(view)
        precondition(controller.view==nil)
        print("Native preview clipping, fit, comparison synchronization and controller lifecycle verified")
    }
}
