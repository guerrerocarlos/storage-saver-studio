import AppKit

/// Weakly tracks actual native view geometry. Bounds are checked in window
/// coordinates at the moment of the gesture, rather than caching mouse-enter
/// events that can become stale when a scroll view moves under the pointer.
final class SliderHitRegions {
    private final class Reference {
        weak var view:NSView?
        init(_ view:NSView){self.view=view}
    }
    private var regions:[String:Reference]=[:]

    func view(_ name:String)->NSView? {regions[name]?.view}

    func register(_ name:String,view:NSView) {
        if regions[name]?.view !== view {regions[name]=Reference(view)}
    }
    func unregister(_ name:String,view:NSView) {
        if regions[name]?.view===view {regions.removeValue(forKey:name)}
    }
    func hit(window:NSWindow,point:NSPoint,orderedNames:[String])->String? {
        var best:(name:String,area:CGFloat,distance:CGFloat)?
        for name in orderedNames {
            guard let view=regions[name]?.view,view.window===window,!view.isHiddenOrHasHiddenAncestor else{continue}
            let visible=view.visibleRect.intersection(view.bounds)
            guard !visible.isEmpty,visible.contains(view.convert(point,from:nil)) else{continue}
            let local=view.convert(point,from:nil)
            let candidate=(name:name,area:visible.width*visible.height,distance:hypot(local.x-visible.midX,local.y-visible.midY))
            if best==nil || candidate.area<best!.area || (candidate.area==best!.area && candidate.distance<best!.distance) {
                best=candidate
            }
        }
        return best?.name
    }
}

/// Passive row background: provide a cursor throughout the visible row
/// without intercepting clicks or native slider/text-field tracking.
final class SliderRowHoverAnchor:NSView {
    var name=""
    weak var registry:SliderHitRegions?
    var pointing=true {
        didSet {if pointing != oldValue {window?.invalidateCursorRects(for:self)}}
    }
    var pointingRect:NSRect {pointing ? bounds.intersection(visibleRect):.zero}
    override func resetCursorRects() {
        super.resetCursorRects()
        let rect=pointingRect
        if !rect.isEmpty {addCursorRect(rect,cursor:.pointingHand)}
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents=true
    }
    override func hitTest(_ point:NSPoint)->NSView? {nil}
}
