import AppKit

@main struct SliderHitTests {
    static func main() {
        _=NSApplication.shared
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:300,height:220),styleMask:[.titled],backing:.buffered,defer:false)
        let scroll=NSScrollView(frame:NSRect(x:0,y:0,width:300,height:220))
        let document=NSView(frame:NSRect(x:0,y:0,width:300,height:500))
        scroll.documentView=document
        window.contentView=scroll
        let regions=SliderHitRegions()
        let a=NSView(frame:NSRect(x:10,y:20,width:270,height:60))
        let b=NSView(frame:NSRect(x:10,y:100,width:270,height:60))
        let c=NSView(frame:NSRect(x:10,y:260,width:270,height:60))
        for (n,v) in [("A",a),("B",b),("C",c)] {document.addSubview(v);regions.register(n,view:v)}
        scroll.contentView.scroll(to:NSPoint(x:0,y:0))
        scroll.reflectScrolledClipView(scroll.contentView)
        window.layoutIfNeeded()
        let order=["A","B","C"]
        let p=a.convert(NSPoint(x:100,y:30),to:nil)
        let q=b.convert(NSPoint(x:100,y:30),to:nil)
        precondition(regions.hit(window:window,point:p,orderedNames:order)=="A")
        precondition(regions.hit(window:window,point:q,orderedNames:order)=="B")
        precondition(regions.hit(window:window,point:q,orderedNames:["A"])==nil)
        scroll.contentView.scroll(to:NSPoint(x:0,y:240))
        scroll.reflectScrolledClipView(scroll.contentView)
        window.layoutIfNeeded()
        let r=c.convert(NSPoint(x:100,y:30),to:nil)
        precondition(regions.hit(window:window,point:r,orderedNames:order)=="C")
        c.isHidden=true
        precondition(regions.hit(window:window,point:r,orderedNames:order)==nil)
        print("Live slider geometry, scroll offset, and hidden-region targeting verified")
    }
}
