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
        let sample=FilmstripNativeCell(frame:.zero)
        var pending=item(0)
        pending.cameraOnly=true
        sample.update(pending,height:128)
        precondition(sample.showsSyncBadge && !sample.showsSavedBadge && pending.accessibleTitle.contains("on camera"))
        sample.update(item(0,id:pending.id),height:128)
        precondition(!sample.showsSyncBadge && !sample.showsSavedBadge)
        let cached=NSImage(size:image.size)
        var restored=FilmstripPresentationItem(id:pending.id,source:pending.source,name:pending.name,
            original:nil,preview:nil,exported:false,phase:.pending,rendered:true,
            disposition:.unmarked,selected:true,active:true)
        let empty=restored
        restored.cachedPreview=cached
        precondition(restored != empty)
        sample.update(restored,height:128)
        precondition(sample.displayedImage===cached && !sample.showsSyncBadge && !sample.showsSavedBadge)
        var complete=item(0,id:pending.id,preview:image,selected:true)
        complete.cachedPreview=cached
        sample.update(complete,height:128)
        precondition(sample.displayedImage===image)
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
        // Real AppKit wheel delivery works with the scrollbar hidden.
        // A discrete wheel packet does not require a trackpad gesture phase.
        let wheel=CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:2,wheel1:0,wheel2:-4,wheel3:0)!
        view.scrollWheel(with:NSEvent(cgEvent:wheel)!)
        let deadline=Date().addingTimeInterval(0.08)
        while Date()<deadline {_=RunLoop.main.run(mode:.default,before:deadline)}
        precondition(view.contentView.bounds.minX>0,"Native horizontal wheel must move the clip origin")
        view.endScrolling()
        activity.removeAll()
        let origin=NSPoint(x:9000,y:0)
        let priorDemand=prefetched
        view.beginScrolling()
        view.contentView.scroll(to:origin);view.reflectScrolledClipView(view.contentView)
        precondition(abs(view.contentView.bounds.minX-origin.x)<1 && view.mountedCount<15)
        precondition(prefetched==priorDemand,"No model demand during scrolling")
        let before=view.displayedItems[2]
        items[2]=item(2,id:before.id,preview:NSImage(size:image.size))
        view.apply(items,height:128,active:nil)
        precondition(view.displayedItems[2]==before,"Coalesce thumbnail updates during gesture")
        precondition(activity==[true] && selection.isEmpty && revealed.isEmpty)
        view.endScrolling()
        precondition(activity==[true,false] && view.displayedItems[2]==items[2])
        precondition(!prefetched.contains(items[0].id) && prefetched.count<20)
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
        var selectionModes:[FilmstripClickSelection]=[]
        cell.choose={id,mode in selection.append(id);selectionModes.append(mode)}
        cell.reveal={url in revealed.append(url)}
        precondition(cell.accessibilityPerformPress() && selection==[id])
        var saved=items[200]
        let exportedURL=URL(fileURLWithPath:"/tmp/synthetic-200.avif")
        saved.exportedURL=exportedURL
        precondition(saved != items[200],"Export target changes must reach mounted cells")
        cell.update(saved,height:128)
        precondition(!cell.showsSavedBadge,"A preview or pending export is not saved")
        let exported=FilmstripPresentationItem(id:id,source:saved.source,name:saved.name,original:saved.original,
            preview:saved.preview,exported:true,phase:.complete,rendered:true,disposition:.unmarked,
            selected:true,active:true,exportedURL:exportedURL)
        cell.update(exported,height:128)
        precondition(cell.showsSavedBadge,"Successful exports show the saved badge")
        cell.layout()
        let images=cell.subviews.compactMap{$0 as? NSImageView}
        let thumbnail=images[0],reviewMark=images[1],checkmark=images[2]
        precondition(checkmark.frame.maxX==thumbnail.frame.maxX-6 &&
                     checkmark.frame.maxY==thumbnail.frame.maxY-6)
        let picked=FilmstripPresentationItem(id:id,source:saved.source,name:saved.name,original:saved.original,
            preview:saved.preview,exported:true,phase:.complete,rendered:true,disposition:.picked,
            selected:true,active:true,exportedURL:exportedURL)
        cell.update(picked,height:128)
        cell.layout()
        precondition(!reviewMark.isHidden && reviewMark.frame.maxX<checkmark.frame.minX &&
                     reviewMark.frame.maxY==checkmark.frame.maxY)
        cell.setFrameSize(NSSize(width:40,height:156))
        cell.layout()
        precondition(thumbnail.frame.contains(reviewMark.frame) && thumbnail.frame.contains(checkmark.frame))
        cell.setFrameSize(NSSize(width:200,height:156))
        for modifiers:NSEvent.ModifierFlags in [[],.command,.shift,[.shift,.command]] {
            let click=NSEvent.mouseEvent(with:.leftMouseDown,location:.zero,modifierFlags:modifiers,
                timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:2,pressure:1)!
            cell.mouseDown(with:click)
        }
        precondition(revealed==[items[200].source,exportedURL,exportedURL,exportedURL] && selection==[id])
        // No saved file must never silently reveal the original.
        cell.update(items[200],height:128)
        precondition(!cell.showsSavedBadge,"Recycled or unsaved photos must not show the saved badge")
        let missingExportClick=NSEvent.mouseEvent(with:.leftMouseDown,location:.zero,modifierFlags:.command,
            timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:2,pressure:1)!
        cell.mouseDown(with:missingExportClick)
        precondition(revealed.count==4)
        let singleClick=NSEvent.mouseEvent(with:.leftMouseDown,location:.zero,modifierFlags:[],
            timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
        cell.mouseDown(with:singleClick)
        precondition(selection==[id,id] && revealed.count==4)
        for modifiers:NSEvent.ModifierFlags in [.shift,.command] {
            let click=NSEvent.mouseEvent(with:.leftMouseDown,location:.zero,modifierFlags:modifiers,
                timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
            cell.mouseDown(with:click)
        }
        precondition(selectionModes==[.replace,.replace,.range,.toggle] && revealed.count==4)
        cell.prepareForReuse()
        precondition(cell.photoID==nil && cell.displayedImage==nil && !cell.showsSavedBadge)
        var evicted=item(501);evicted.aspect=0.75
        precondition(evicted.imageWidth(height:128)==96)
        // The normal small carousel now retains all native cells just like
        // the static diagnostic, and an independent store hands it snapshots.
        let retainedWindow=NSWindow(contentRect:NSRect(x:0,y:0,width:640,height:172),
            styleMask:[.titled],backing:.buffered,defer:false)
        let retained=NativeFilmstripView(frame:NSRect(x:0,y:0,width:640,height:172))
        retainedWindow.contentView=retained
        let store=FilmstripPresentationStore()
        let initial=Array(items.prefix(20))
        var retainedDemandCount=0,retainedMotion:[Bool]=[]
        retained.onPrefetch={_ in retainedDemandCount+=1}
        retained.onScrollActivity={retainedMotion.append($0)}
        store.publish(initial,active:nil)
        store.attach(retained,height:128)
        retainedWindow.layoutIfNeeded()
        precondition(retained.mountedCount==20)
        precondition(!retained.contentView.postsBoundsChangedNotifications)
        let stableCells=retained.documentView!.subviews.compactMap{$0 as? FilmstripNativeCell}.map{ObjectIdentifier($0)}
        let beforePasses=retained.cellReconciliationCount,beforeDemand=retainedDemandCount
        retained.beginScrolling()
        for x in stride(from:0,through:2500,by:10) {
            retained.contentView.scroll(to:NSPoint(x:x,y:0))
            retained.reflectScrolledClipView(retained.contentView)
            retained.beginScrolling()
        }
        precondition(retained.cellReconciliationCount==beforePasses && retainedDemandCount==beforeDemand,
                     "No presentation work for any scroll delta in a retained carousel")
        var changed=initial
        changed[2]=item(2,id:initial[2].id,preview:NSImage(size:image.size))
        store.publish(changed,active:nil)
        precondition(retained.displayedItems==initial && retained.cellReconciliationCount==beforePasses)
        retained.endScrolling()
        precondition(retained.displayedItems==changed && retainedDemandCount==beforeDemand+1)
        precondition(retainedMotion==[true,false])
        precondition(retained.documentView!.subviews.compactMap{$0 as? FilmstripNativeCell}.map{ObjectIdentifier($0)}==stableCells)
        print("Retained live carousel: 251 scroll offsets, zero cell reconciliations or viewport publications during motion")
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
        let staticWheel=CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:2,wheel1:0,wheel2:-4,wheel3:0)!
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
