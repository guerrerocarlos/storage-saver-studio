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
        view.onScrollActivity={activity.append($0)}
        view.onSelect={id,_ in selection.append(id)}
        view.onReveal={revealed.append($0)}
        view.apply(items,height:128,active:nil)
        window.layoutIfNeeded()
        precondition(view.mountedCount<15 && view.mountedCount>0,"Virtualize a long carousel")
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
        let before=view.displayedItems[2]
        items[2]=item(2,id:before.id,preview:NSImage(size:image.size))
        view.apply(items,height:128,active:nil)
        precondition(view.displayedItems[2]==before,"Coalesce thumbnail updates during gesture")
        precondition(activity==[true] && selection.isEmpty && revealed.isEmpty)
        view.endScrolling()
        precondition(activity==[true,false] && view.displayedItems[2]==items[2])
        precondition(abs(view.contentView.bounds.minX-origin.x)<1,"Thumbnail completion cannot snap scroll position")
        let id=items[200].id
        items[200]=item(200,id:id,selected:true)
        view.apply(items,height:128,active:id)
        precondition(view.contentView.bounds.minX>30000,"Programmatic selection remains centered")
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
        print("Native filmstrip virtualization, scroll isolation, coalesced thumbnails, selection and Finder reveal verified")
    }
}
