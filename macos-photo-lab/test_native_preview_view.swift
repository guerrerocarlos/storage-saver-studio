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
        precondition(PhotoNavigationKeys.direction(keyCode:123,modifiers:[.shift,.numericPad,.function]) == -1)
        precondition(PhotoNavigationKeys.direction(keyCode:124,modifiers:.shift)==1)
        precondition(PhotoNavigationKeys.direction(keyCode:124,modifiers:[])==nil)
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
        // A second native pane with half the pixel dimensions must frame
        // the same composition, and user interactions work both ways.
        let referenceView=ZoomablePreviewView(frame:CGRect(x:0,y:0,width:550,height:430))
        root.addSubview(referenceView)
        controller.attach(referenceView,role:.reference)
        let small=NSImage(size:CGSize(width:600,height:400))
        referenceView.update(image:small,hdr:false,reference:small,source:source)
        func closeFrames() {
            let a=view.imageFrame,b=referenceView.imageFrame
            precondition(abs(a.width-b.width)<0.0001 && abs(a.height-b.height)<0.0001)
            precondition(abs(a.minX-b.minX)<0.0001 && abs(a.minY-b.minY)<0.0001)
        }
        closeFrames()
        controller.select(.multiple(3));closeFrames()
        let stepStart=view.imageFrame
        controller.step(inward:true);closeFrames()
        precondition(abs(view.imageFrame.width-stepStart.width*1.25)<0.0001)
        controller.step(inward:false);closeFrames()
        precondition(abs(view.imageFrame.width-stepStart.width)<0.0001)
        view.pan(by:CGSize(width:64,height:-55));closeFrames()
        referenceView.zoom(by:1.25,at:CGPoint(x:190,y:175));closeFrames()
        referenceView.pan(by:CGSize(width:-95,height:35));closeFrames()
        view.zoom(by:0.9,at:CGPoint(x:270,y:190));closeFrames()
        // A panel resize recomputes the linked fit-relative scale without
        // moving or resetting the authoritative live view.
        let beforeResize=view.imageFrame
        referenceView.setFrameSize(CGSize(width:400,height:430))
        referenceView.layout()
        precondition(view.imageFrame==beforeResize)
        precondition(abs(view.linkedTransform.fitMultiple!-referenceView.linkedTransform.fitMultiple!)<0.0001)
        referenceView.setFrameSize(view.bounds.size);referenceView.layout();closeFrames()
        referenceView.select(.fit);closeFrames()
        let similar=NSImage(size:CGSize(width:610,height:400))
        referenceView.update(image:similar,hdr:false,reference:similar,source:source)
        referenceView.zoom(by:2,at:CGPoint(x:250,y:200))
        precondition(view.hasOverflow)
        precondition(abs(view.linkedTransform.fitMultiple!-referenceView.linkedTransform.fitMultiple!)<0.0001)
        referenceView.update(image:small,hdr:false,reference:small,source:source);closeFrames()
        referenceView.select(.fit);closeFrames()
        precondition(!view.hasOverflow && !referenceView.hasOverflow)
        // A newly mounted reference aligns to existing live zoom, not vice versa.
        controller.detach(referenceView)
        controller.select(.multiple(4));view.pan(by:CGSize(width:30,height:50))
        let retained=view.imageFrame
        controller.attach(referenceView,role:.reference)
        controller.geometryChanged(referenceView)
        closeFrames();precondition(view.imageFrame==retained)
        let portrait=NSImage(size:CGSize(width:400,height:600))
        referenceView.update(image:portrait,hdr:false,reference:portrait,source:source)
        referenceView.zoom(by:2,at:CGPoint(x:220,y:175))
        precondition(view.imageFrame==retained,"Incompatible framing must remain independent")
        let independent=referenceView.imageFrame
        view.pan(by:CGSize(width:12,height:20))
        precondition(referenceView.imageFrame==independent)
        referenceView.update(image:small,hdr:false,reference:small,source:UUID())
        let newOwner=referenceView.imageFrame
        view.pan(by:CGSize(width:10,height:10))
        precondition(referenceView.imageFrame==newOwner,"Stale references cannot drive a different photo")
        controller.detach(referenceView)
        precondition(controller.view===view && controller.referenceView==nil)
        print("Native bidirectional pan and zoom, different pixel sizes, fit shortcuts, remount alignment, incompatible aspect and owner isolation verified")
        // A miniature displayed immediately on photo selection keeps its
        // zoom and pan when upgraded to a full preview of the same owner.
        let interimOwner=UUID()
        let miniature=NSImage(size:CGSize(width:240,height:160))
        view.update(image:miniature,hdr:false,reference:miniature,source:interimOwner,provisional:true)
        precondition(view.displayImage===miniature && !view.hasOverflow)
        view.zoom(by:1.5,at:CGPoint(x:270,y:210))
        view.pan(by:CGSize(width:35,height:-12))
        let interimFrame=view.imageFrame
        view.update(image:image,hdr:false,reference:image,source:interimOwner,provisional:false)
        precondition(view.displayImage===image)
        precondition(abs(view.imageFrame.width-interimFrame.width)<0.0001 && abs(view.imageFrame.minX-interimFrame.minX)<0.0001)
        precondition(abs(view.imageFrame.height-interimFrame.height)<0.0001 && abs(view.imageFrame.minY-interimFrame.minY)<0.0001)
        view.update(image:next,hdr:false,reference:next,source:UUID())
        precondition(!view.hasOverflow && view.displayImage===next)
        print("Immediate miniature presentation, seamless full-preview upgrade and source reset verified")
        controller.presentationProvider={nil}
        controller.refresh(fallback:stale)
        precondition(view.displayImage==nil,"A cleared model cannot be replaced by a stale snapshot")
        controller.detach(view)
        precondition(controller.view==nil)
        print("Native preview clipping, fit, three actual selected raster colors, stale snapshot rejection, single-image transitions and controller lifecycle verified")
    }
}
