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
        // Exercise the authoritative provider with distinct raster colors,
        // including a stale SwiftUI fallback after each selector click.
        let original=NSImage(size:image.size,flipped:false){r in NSColor.red.setFill();r.fill();return true}
        let adjustment=NSImage(size:image.size,flipped:false){r in NSColor.green.setFill();r.fill();return true}
        let encoded=NSImage(size:image.size,flipped:false){r in NSColor.blue.setFill();r.fill();return true}
        var selected=PreviewPresentation(image:adjustment,reference:adjustment,hdr:false,source:source,mode:.adjustments)
        controller.presentationProvider={selected}
        let stale=selected
        func assertRaster(_ expected:NSImage,mode:PhotoPreviewMode,channel:Int) {
            controller.refresh(fallback:stale)
            precondition(view.displayImage===expected && view.displayMode==mode)
            view.layoutSubtreeIfNeeded();view.displayIfNeeded()
            let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds)!
            view.cacheDisplay(in:view.bounds,to:bitmap)
            let pixel=bitmap.colorAt(x:bitmap.pixelsWide/2,y:bitmap.pixelsHigh/2)!.usingColorSpace(.deviceRGB)!
            let values=[pixel.redComponent,pixel.greenComponent,pixel.blueComponent]
            precondition(values[channel]>0.65 && values.enumerated().filter{$0.offset != channel}.allSatisfy{values[channel]-$0.element>0.25},
                         "The selected raster must actually be drawn, not just stored in the image view")
        }
        selected = .init(image:original,reference:adjustment,hdr:false,source:source,mode:.original)
        assertRaster(original,mode:.original,channel:0)
        selected = .init(image:encoded,reference:adjustment,hdr:false,source:source,mode:.encoded)
        assertRaster(encoded,mode:.encoded,channel:2)
        selected = .init(image:adjustment,reference:adjustment,hdr:false,source:source,mode:.adjustments)
        assertRaster(adjustment,mode:.adjustments,channel:1)
        controller.presentationProvider={nil}
        controller.refresh(fallback:stale)
        precondition(view.displayImage==nil,"A cleared model cannot be replaced by a stale snapshot")
        controller.detach(view)
        precondition(controller.view==nil)
        print("Native preview clipping, fit, three actual selected raster colors, stale snapshot rejection, single-image transitions and controller lifecycle verified")
    }
}
