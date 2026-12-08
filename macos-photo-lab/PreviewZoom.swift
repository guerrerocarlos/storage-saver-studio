import AppKit
import SwiftUI

/// View-only transform; never changes the RAW development or export settings.
struct PreviewZoomGeometry {
    enum Preset { case fit, actual, multiple(Int) }
    var magnification:CGFloat? = nil // nil tracks the fitted scale as the viewport changes.
    var center=CGPoint(x:0.5,y:0.5)

    func fitScale(pixels:CGSize,viewport:CGSize)->CGFloat {
        guard pixels.width>0,pixels.height>0,viewport.width>0,viewport.height>0 else{return 1}
        return min(viewport.width/pixels.width,viewport.height/pixels.height)
    }
    func scale(pixels:CGSize,viewport:CGSize,backing:CGFloat)->CGFloat {
        magnification.map{$0/max(1,backing)} ?? fitScale(pixels:pixels,viewport:viewport)
    }
    func frame(pixels:CGSize,viewport:CGSize,backing:CGFloat)->CGRect {
        let s=scale(pixels:pixels,viewport:viewport,backing:backing)
        let size=CGSize(width:pixels.width*s,height:pixels.height*s)
        return CGRect(x:origin(size.width,viewport.width,center.x),y:origin(size.height,viewport.height,center.y),width:size.width,height:size.height)
    }
    private func origin(_ length:CGFloat,_ available:CGFloat,_ fraction:CGFloat)->CGFloat {
        if length<=available {return (available-length)/2}
        return min(0,max(available-length,available/2-fraction*length))
    }
    mutating func select(_ preset:Preset) {
        switch preset {
        case .fit:magnification=nil
        case .actual:magnification=1
        case .multiple(let factor):magnification=CGFloat(min(8,max(1,factor)))
        }
        center=CGPoint(x:0.5,y:0.5)
    }
    mutating func pan(by delta:CGSize,pixels:CGSize,viewport:CGSize,backing:CGFloat) {
        let old=frame(pixels:pixels,viewport:viewport,backing:backing)
        setOrigin(CGPoint(x:old.minX+delta.width,y:old.minY+delta.height),size:old.size,viewport:viewport)
    }
    mutating func zoom(by factor:CGFloat,at anchor:CGPoint,pixels:CGSize,viewport:CGSize,backing:CGFloat) {
        let old=frame(pixels:pixels,viewport:viewport,backing:backing)
        guard old.width>0,old.height>0,factor.isFinite,factor>0 else{return}
        let fit=fitScale(pixels:pixels,viewport:viewport)*backing
        let current=scale(pixels:pixels,viewport:viewport,backing:backing)*backing
        magnification=max(min(fit,1),min(max(8,fit),current*factor))
        let size=frame(pixels:pixels,viewport:viewport,backing:backing).size
        let fraction=CGPoint(x:(anchor.x-old.minX)/old.width,y:(anchor.y-old.minY)/old.height)
        setOrigin(CGPoint(x:anchor.x-fraction.x*size.width,y:anchor.y-fraction.y*size.height),size:size,viewport:viewport)
    }
    private mutating func setOrigin(_ point:CGPoint,size:CGSize,viewport:CGSize) {
        center.x=size.width>viewport.width ? (viewport.width/2-min(0,max(viewport.width-size.width,point.x)))/size.width:0.5
        center.y=size.height>viewport.height ? (viewport.height/2-min(0,max(viewport.height-size.height,point.y)))/size.height:0.5
    }
}

// The photo backdrop shares the native viewer's exact image and frame.
// No SwiftUI state publication is needed when panning or magnifying.
final class PreviewZoomController {
    weak var view:ZoomablePreviewView?
    weak var backdrop:PreviewBackdropView?
    func select(_ preset:PreviewZoomGeometry.Preset) {view?.select(preset)}
    func attach(_ view:ZoomablePreviewView) {
        self.view=view;view.controller=self;syncBackdrop()
    }
    func attachBackdrop(_ backdrop:PreviewBackdropView) {
        self.backdrop=backdrop;backdrop.controller=self;syncBackdrop()
    }
    func detach(_ view:ZoomablePreviewView) {
        if self.view===view {self.view=nil;backdrop?.clear()}
    }
    func syncBackdrop() {
        guard let backdrop=backdrop,let view=view,let window=view.window,
              backdrop.window===window,view.hasOverflow,let image=view.displayImage else {
            backdrop?.clear();return
        }
        // Both views are flipped. Convert through their common window to
        // keep the same photograph perfectly aligned beneath the panels.
        let frame=view.convert(view.imageFrame,to:backdrop)
        backdrop.update(image:image,hdr:view.displayHDR,frame:frame)
    }
}

final class PreviewBackdropView:NSView {
    private let display=NSImageView()
    weak var controller:PreviewZoomController?
    override var isFlipped:Bool {true}
    override init(frame:NSRect) {
        super.init(frame:frame)
        wantsLayer=true;layer?.masksToBounds=true
        display.imageScaling = .scaleAxesIndependently
        display.animates=false;display.isHidden=true
        addSubview(display)
        setAccessibilityElement(false)
    }
    required init?(coder:NSCoder){fatalError("init(coder:) has not been implemented")}
    override func hitTest(_ point:NSPoint)->NSView? {nil}
    override func layout() {super.layout();controller?.syncBackdrop()}
    override func viewDidMoveToWindow() {super.viewDidMoveToWindow();controller?.syncBackdrop()}
    func clear() {
        if !display.isHidden {display.isHidden=true}
        if display.image != nil {display.image=nil}
    }
    func update(image:NSImage,hdr:Bool,frame:CGRect) {
        if display.image !== image {display.image=image}
        let range:NSImage.DynamicRange=hdr ? .high:.standard
        if display.preferredImageDynamicRange != range {display.preferredImageDynamicRange=range}
        if display.frame != frame {display.frame=frame}
        if display.isHidden {display.isHidden=false}
    }
    var imageFrame:CGRect {display.frame}
    var image:NSImage? {display.isHidden ? nil:display.image}
}
struct PreviewBackdrop:NSViewRepresentable {
    let controller:PreviewZoomController
    func makeNSView(context:Context)->PreviewBackdropView {
        let view=PreviewBackdropView(frame:.zero)
        controller.attachBackdrop(view)
        return view
    }
    func updateNSView(_ view:PreviewBackdropView,context:Context) {controller.attachBackdrop(view)}
}

final class ZoomablePreviewView:NSView {
    private let display=NSImageView()
    private var geometry=PreviewZoomGeometry()
    private var pixels=CGSize.zero
    private var source:UUID?
    private weak var sizingReference:NSImage?
    private var lastViewport=CGSize.zero
    private var lastBacking:CGFloat=0
    private var dragging=false
    weak var controller:PreviewZoomController?
    var imageFrame:CGRect {display.frame}
    var displayImage:NSImage? {display.image}
    var displayHDR:Bool {display.preferredImageDynamicRange == .high}
    var hasOverflow:Bool {display.frame.width>bounds.width+0.5 || display.frame.height>bounds.height+0.5}
    private var backing:CGFloat {window?.backingScaleFactor ?? 1}
    override var isFlipped:Bool {true}
    override init(frame:NSRect) {
        super.init(frame:frame)
        wantsLayer=true;layer?.masksToBounds=true
        display.imageScaling = .scaleAxesIndependently
        display.animates=false
        addSubview(display)
    }
    required init?(coder:NSCoder) {fatalError("init(coder:) has not been implemented")}
    override func hitTest(_ point:NSPoint)->NSView? {super.hitTest(point)==nil ? nil:self}
    func update(image:NSImage,hdr:Bool,reference:NSImage,source:UUID?) {
        let sourceChanged=self.source != source
        if sourceChanged {self.source=source;geometry.select(.fit)}
        let sizeChanged=sizingReference !== reference
        if sizeChanged {
            sizingReference=reference
            let rep=reference.representations.filter{$0.pixelsWide>0 && $0.pixelsHigh>0}.max{a,b in a.pixelsWide*a.pixelsHigh < b.pixelsWide*b.pixelsHigh}
            let size=rep.map{CGSize(width:$0.pixelsWide,height:$0.pixelsHigh)} ?? reference.size
            if size.width>0,size.height>0 {pixels=size}
        }
        if hdr {
            if display.preferredImageDynamicRange != .high {display.preferredImageDynamicRange = .high}
        } else if display.preferredImageDynamicRange != .standard {display.preferredImageDynamicRange = .standard}
        if display.image !== image {display.image=image}
        if sourceChanged || sizeChanged {refresh()}
        else {controller?.syncBackdrop()}
    }
    func select(_ preset:PreviewZoomGeometry.Preset) {geometry.select(preset);refresh()}
    override func layout() {super.layout();refresh()}
    override func viewDidChangeBackingProperties() {super.viewDidChangeBackingProperties();refresh()}
    override func viewDidMoveToWindow() {super.viewDidMoveToWindow();refresh()}
    override func viewWillMove(toWindow newWindow:NSWindow?) {
        if newWindow==nil {controller?.detach(self)}
        super.viewWillMove(toWindow:newWindow)
    }
    private func refresh() {
        let viewport=bounds.size,scale=backing
        let frame=geometry.frame(pixels:pixels,viewport:viewport,backing:scale)
        let frameChanged=display.frame != frame
        let viewportChanged=lastViewport != viewport || lastBacking != scale
        if frameChanged {display.frame=frame}
        if frameChanged || viewportChanged {
            lastViewport=viewport;lastBacking=scale
            window?.invalidateCursorRects(for:self)
        }
        controller?.syncBackdrop()
    }
    private var canPan:Bool {hasOverflow}
    override func resetCursorRects() {
        if canPan {addCursorRect(bounds,cursor:dragging ? .closedHand:.openHand)}
    }
    override func mouseDown(with event:NSEvent) {
        if event.clickCount==2 {
            select(geometry.magnification==nil ? .actual:.fit)
            return
        }
        dragging=canPan
        if dragging {NSCursor.closedHand.set()}
    }
    override func mouseDragged(with event:NSEvent) {
        guard dragging else{return}
        geometry.pan(by:CGSize(width:event.deltaX,height:event.deltaY),pixels:pixels,viewport:bounds.size,backing:backing)
        refresh()
    }
    override func mouseUp(with event:NSEvent) {
        dragging=false
        if canPan {NSCursor.openHand.set()} else {NSCursor.arrow.set()}
        window?.invalidateCursorRects(for:self)
    }
    private func zoom(_ factor:CGFloat,event:NSEvent) {
        geometry.zoom(by:factor,at:convert(event.locationInWindow,from:nil),pixels:pixels,viewport:bounds.size,backing:backing)
        refresh()
    }
    override func magnify(with event:NSEvent) {zoom(max(0.1,1+event.magnification),event:event)}
    override func scrollWheel(with event:NSEvent) {
        if !event.hasPreciseScrollingDeltas || event.modifierFlags.contains(.command) {
            zoom(exp(event.scrollingDeltaY*(event.hasPreciseScrollingDeltas ? 0.015:0.15)),event:event)
        } else {
            geometry.pan(by:CGSize(width:event.scrollingDeltaX,height:event.scrollingDeltaY),pixels:pixels,viewport:bounds.size,backing:backing)
            refresh()
        }
    }
}

struct ZoomablePreview:NSViewRepresentable,Equatable {
    let image:NSImage
    let reference:NSImage
    let hdr:Bool
    let source:UUID?
    let controller:PreviewZoomController
    static func ==(lhs:Self,rhs:Self)->Bool {
        lhs.image===rhs.image && lhs.reference===rhs.reference && lhs.hdr==rhs.hdr &&
        lhs.source==rhs.source && lhs.controller===rhs.controller
    }
    func makeNSView(context:Context)->ZoomablePreviewView {
        let view=ZoomablePreviewView(frame:.zero)
        view.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        view.setContentCompressionResistancePriority(.defaultLow,for:.vertical)
        controller.attach(view)
        return view
    }
    func updateNSView(_ view:ZoomablePreviewView,context:Context) {
        controller.attach(view)
        view.update(image:image,hdr:hdr,reference:reference,source:source)
    }
    static func dismantleNSView(_ view:ZoomablePreviewView,coordinator:()) {view.controller?.detach(view)}
}
