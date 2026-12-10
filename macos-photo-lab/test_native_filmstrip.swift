import AppKit

@main struct NativeFilmstripTests {
    static func main() {
        _=NSApplication.shared
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:640,height:172),styleMask:[.titled],backing:.buffered,defer:false)
        let view=NativeFilmstripView(frame:NSRect(x:0,y:0,width:640,height:172))
        window.contentView=view
        let image=NSImage(size:NSSize(width:384,height:256))
        func item(_ index:Int,id:UUID=UUID(),preview:NSImage?=nil,selected:Bool=false)->FilmstripPresentationItem {
            .init(id:id,source:URL(fileURLWithPath:"/tmp/synthetic-\(index).jpg"),name:"Synthetic \(index)",
                  original:image,preview:preview,exported:false,phase:preview==nil ? .pending:.complete,
                  rendered:preview != nil,disposition:.unmarked,selected:selected,active:selected)
        }
        var items=(0..<500).map{item($0)}
        var activity:[Bool]=[],selection:[UUID]=[],revealed:[URL]=[]
        var prefetched:[UUID]=[]
        view.onPrefetch={prefetched=$0}
        view.onScrollActivity={activity.append($0)}
        view.onSelect={id,_ in selection.append(id)}
        view.onReveal={revealed.append($0)}
        view.apply(items,height:128,active:nil)
        window.layoutIfNeeded()
        precondition(view.mountedCount<15 && view.mountedCount>0,"Virtualize a long carousel")
        precondition(prefetched.contains(items[0].id) && prefetched.count<20 && !prefetched.contains(items[200].id))
        // Real AppKit scroll-wheel delivery works with the scrollbar hidden.
        let wheel=CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,wheel1:0,wheel2:-120,wheel3:0)!
        view.scrollWheel(with:NSEvent(cgEvent:wheel)!)
        let deadline=Date().addingTimeInterval(0.08)
        while Date()<deadline {_=RunLoop.main.run(mode:.default,before:deadline)}
        precondition(view.contentView.bounds.minX>0,"Native horizontal wheel must move the clip origin")
        view.endScrolling()
        activity.removeAll()
        let origin=NSPoint(x:9000,y:0)
        view.beginScrolling()
        view.contentView.scroll(to:origin);view.reflectScrolledClipView(view.contentView)
        precondition(abs(view.contentView.bounds.minX-origin.x)<1 && view.mountedCount<15)
        precondition(!prefetched.contains(items[0].id) && prefetched.count<20)
        let before=view.displayedItems[2]
        items[2]=item(2,id:before.id,preview:NSImage(size:image.size))
        view.apply(items,height:128,active:nil)
        precondition(view.displayedItems[2]==before,"Coalesce thumbnail updates during gesture")
        precondition(activity==[true] && selection.isEmpty && revealed.isEmpty)
        view.endScrolling()
        precondition(activity==[true,false] && view.displayedItems[2]==items[2])
        precondition(abs(view.contentView.bounds.minX-origin.x)<1,"Thumbnail completion cannot snap scroll position")
        let id=items[200].id
        let edited=NSImage(size:image.size)
        items[200]=item(200,id:id,preview:edited,selected:true)
        view.apply(items,height:128,active:id)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            precondition(view.centering,"Selection should animate rather than jump")
            // Simulate the heavy main-thread selection/reconciliation that
            // previously consumed the whole 200 ms wall-clock animation.
            Thread.sleep(forTimeInterval:0.38)
            let midDeadline=Date().addingTimeInterval(0.07)
            while Date()<midDeadline {_=RunLoop.main.run(mode:.default,before:midDeadline)}
            precondition(view.centering && view.contentView.bounds.minX>origin.x && view.contentView.bounds.minX<39000, "A late first frame must not jump to the target")
        }
        let centerDeadline=Date().addingTimeInterval(0.8)
        while Date()<centerDeadline && view.centering {_=RunLoop.main.run(mode:.default,before:centerDeadline)}
        precondition(!view.centering && view.contentView.bounds.minX>30000,"Programmatic selection remains centered")
        let mounted=view.documentView!.subviews.compactMap{$0 as? FilmstripNativeCell}.first{$0.photoID==id}!
        precondition(mounted.displayedImage===edited && view.hoveredPhotoID==nil)
        // A genuine pointer movement compares only the hovered photo.
        let point=mounted.convert(NSPoint(x:mounted.bounds.midX,y:mounted.bounds.midY),to:nil)
        view.updateHover(at:point)
        precondition(view.hoveredPhotoID==id && mounted.displayedImage===image)
        view.beginScrolling()
        precondition(view.hoveredPhotoID==nil && mounted.displayedImage===edited)
        view.endScrolling()
        precondition(view.hoveredPhotoID==nil && mounted.displayedImage===edited,
                     "Stationary cursor must not restore original after horizontal scroll")
        view.updateHover(at:point)
        precondition(view.hoveredPhotoID==id && mounted.displayedImage===image)
        view.updateHover(at:NSPoint(x:-100,y:-100))
        precondition(view.hoveredPhotoID==nil && mounted.displayedImage===edited)
        let large=CGContext(data:nil,width:1440,height:960,bitsPerComponent:8,bytesPerRow:1440*4,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        let compact=FilmstripThumbnailImage.make(large)!
        let raster=compact.cgImage(forProposedRect:nil,context:nil,hints:nil)!
        precondition(raster.width==384 && raster.height==256 && compact.size==NSSize(width:384,height:256))

        precondition(selection.isEmpty && revealed.isEmpty && view.mountedCount<15)
        // Test actual native cell click and keyboard-accessible activation.
        let cell=FilmstripNativeCell(frame:NSRect(x:0,y:0,width:200,height:156))
        cell.update(items[200],height:128)
        cell.choose={id,_ in selection.append(id)}
        cell.reveal={url in revealed.append(url)}
        precondition(cell.accessibilityPerformPress() && selection==[id])
        let click=NSEvent.mouseEvent(with:.leftMouseDown,location:.zero,modifierFlags:.command,
            timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:2,pressure:1)!
        cell.mouseDown(with:click)
        precondition(revealed==[items[200].source] && selection==[id])
        cell.prepareForReuse()
        precondition(cell.photoID==nil && cell.displayedImage==nil)
        var evicted=item(501);evicted.aspect=0.75
        precondition(evicted.imageWidth(height:128)==96)
        // The static diagnostic mounts its frozen cells once. It never
        // creates/recycles cells while scrolling or switches to an original.
        let frozen=items.prefix(40).map{$0.frozen(image:$0.normal)}
        let diagnostic=StaticCarouselWindow(width:640,thumbnailHeight:128)
        diagnostic.install(items:frozen,total:frozen.count)
        let staticView=diagnostic.contentView!.subviews.compactMap{$0 as? StaticFilmstripScrollView}.first!
        diagnostic.layoutIfNeeded()
        precondition(staticView.mountedCount==40 && staticView.snapshot==frozen)
        let firstCell=staticView.documentView!.subviews.compactMap{$0 as? FilmstripNativeCell}.first!
        let firstImage=firstCell.displayedImage
        precondition(!firstCell.interactive && firstCell.toolTip==nil && !firstCell.accessibilityPerformPress())
        firstCell.setHovered(true)
        precondition(firstCell.displayedImage===firstImage)
        let staticWheel=CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,wheel1:0,wheel2:-120,wheel3:0)!
        staticView.scrollWheel(with:NSEvent(cgEvent:staticWheel)!)
        let staticDeadline=Date().addingTimeInterval(0.08)
        while Date()<staticDeadline {_=RunLoop.main.run(mode:.default,before:staticDeadline)}
        precondition(staticView.contentView.bounds.minX>0,"Static native scroll must move")
        staticView.contentView.scroll(to:NSPoint(x:3000,y:0))
        staticView.reflectScrolledClipView(staticView.contentView)
        precondition(staticView.mountedCount==40 && staticView.snapshot==frozen)
        precondition(staticView.documentView!.subviews.first===firstCell && firstCell.displayedImage===firstImage)
        diagnostic.close()
        print("Frozen static carousel scrolls with all cells mounted once and no interaction or raster replacement")
        var clock=FilmstripCenteringClock()
        let first=clock.advance(now:1)
        let delayed=clock.advance(now:10)
        precondition(first>0 && delayed<0.2 && delayed>first)
        var frames=2
        while clock.advance(now:10+Double(frames)/30)<1 {frames+=1}
        precondition(frames>=10)
        print("Centering clock survives a delayed main run loop, with \(frames) intermediate ticks")
        print("Native filmstrip virtualization, animated centering, edited thumbnail restoration, physical hover, bounded thumbnail raster and Finder reveal verified")
    }
}
