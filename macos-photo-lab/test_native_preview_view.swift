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
        precondition(PhotoNavigationKeys.direction(keyCode:123,modifiers:.command)==(-1))
        precondition(PhotoNavigationKeys.direction(keyCode:124,modifiers:[.command,.option,.numericPad])==1)
        precondition(PhotoNavigationKeys.direction(keyCode:123,modifiers:.option)==nil)
        precondition(PhotoNavigationKeys.direction(keyCode:124,modifiers:[.command,.shift])==nil)
        let next=NSImage(size:CGSize(width:800,height:1200),flipped:false){r in
            NSColor.blue.setFill();r.fill();return true
        }
        let nextSource=UUID()
        view.update(image:next,hdr:false,reference:next,source:nextSource)
        precondition(view.displayImage===next)
        precondition(view.subviews.compactMap{$0 as? NSImageView}.count==1,"Never retain an outgoing landscape overlay")
        precondition(view.imageFrame.height>view.imageFrame.width,"New portrait geometry is installed immediately")
        let live=NSImage(size:next.size)
        view.update(image:live,hdr:false,reference:next,source:nextSource)
        precondition(view.displayImage===live,"Same-photo live frames stay immediate")
        view.update(image:image,hdr:true,reference:image,source:source)
        precondition(view.displayImage===image && view.imageFrame.width>view.imageFrame.height)
        precondition(view.subviews.compactMap{$0 as? NSImageView}.count==1,"Rapid reverse switch must not retain a portrait overlay")
        controller.detach(view)
        precondition(controller.view==nil)
        print("Native preview clipping, fit, comparison synchronization, single-image portrait/landscape transitions and controller lifecycle verified")
    }
}
