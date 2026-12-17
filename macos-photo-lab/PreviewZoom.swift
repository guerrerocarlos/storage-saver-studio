import AppKit
import SwiftUI
import QuartzCore

/// View-only transform; never changes the RAW development or export settings.
struct PreviewZoomGeometry {
    enum Preset { case fit, actual, multiple(Int) }
    struct LinkedTransform:Equatable {
        let fitMultiple:CGFloat? // nil preserves fit-to-window mode
        let center:CGPoint
    }

    /// Ratios within 5% are close enough for a useful visual comparison.
    static func compatibleAspect(_ a:CGSize,_ b:CGSize)->Bool {
        guard a.width>0,a.height>0,b.width>0,b.height>0 else{return false}
        let first=a.width/a.height,second=b.width/b.height
        return max(first,second)/min(first,second)<=1.05
    }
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
    func linkedTransform(pixels:CGSize,viewport:CGSize,backing:CGFloat)->LinkedTransform {
        let fit=fitScale(pixels:pixels,viewport:viewport)*max(1,backing)
        return LinkedTransform(fitMultiple:magnification.map{$0/fit},center:center)
    }
    mutating func applyLinked(_ transform:LinkedTransform,pixels:CGSize,viewport:CGSize,backing:CGFloat) {
        magnification=transform.fitMultiple.map{$0*fitScale(pixels:pixels,viewport:viewport)*max(1,backing)}
        center=transform.center
    }
    func zoomLimits(pixels:CGSize,viewport:CGSize,backing:CGFloat)->ClosedRange<CGFloat> {
        let fit=fitScale(pixels:pixels,viewport:viewport)*max(1,backing)
        return min(fit,1)...max(8,fit)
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
    mutating func zoom(by factor:CGFloat,at anchor:CGPoint,pixels:CGSize,viewport:CGSize,backing:CGFloat,limits:ClosedRange<CGFloat>?=nil) {
        let old=frame(pixels:pixels,viewport:viewport,backing:backing)
        guard old.width>0,old.height>0,factor.isFinite,factor>0 else{return}
        let range=limits ?? zoomLimits(pixels:pixels,viewport:viewport,backing:backing)
        let current=scale(pixels:pixels,viewport:viewport,backing:backing)*backing
        magnification=max(range.lowerBound,min(range.upperBound,current*factor))
        let size=frame(pixels:pixels,viewport:viewport,backing:backing).size
        let fraction=CGPoint(x:(anchor.x-old.minX)/old.width,y:(anchor.y-old.minY)/old.height)
        setOrigin(CGPoint(x:anchor.x-fraction.x*size.width,y:anchor.y-fraction.y*size.height),size:size,viewport:viewport)
    }
    private mutating func setOrigin(_ point:CGPoint,size:CGSize,viewport:CGSize) {
        center.x=size.width>viewport.width ? (viewport.width/2-min(0,max(viewport.width-size.width,point.x)))/size.width:0.5
        center.y=size.height>viewport.height ? (viewport.height/2-min(0,max(viewport.height-size.height,point.y)))/size.height:0.5
    }
}

enum PhotoNavigationKeys {
    static func direction(keyCode:UInt16,modifiers:NSEvent.ModifierFlags)->Int? {
        let flags=modifiers.intersection([.command,.option,.control,.shift])
        guard flags == .shift || flags == .command || flags == [.command,.option] else{return nil}
        if keyCode==123 {return -1}
        if keyCode==124 {return 1}
        return nil
    }
}

/// The selected mode travels with the exact raster, rather than deriving
/// the native view and the footer from separate state snapshots.
struct PreviewPresentation:Equatable {
    let image:NSImage
    let reference:NSImage
    let hdr:Bool
    let source:UUID?
    let mode:PhotoPreviewMode
    var provisional=false
    static func ==(a:Self,b:Self)->Bool {
        a.image===b.image && a.reference===b.reference && a.hdr==b.hdr && a.source==b.source && a.mode==b.mode && a.provisional==b.provisional
    }
}

enum PreviewPaneRole:Equatable {case live,reference}

final class PreviewZoomController {
    weak var view:ZoomablePreviewView?
    weak var referenceView:ZoomablePreviewView?
    /// The model owns the latest selection even while SwiftUI is reconciling
    /// an older body snapshot. Never replay that snapshot over a live frame.
    var presentationProvider:(()->PreviewPresentation?)?
    func refresh(fallback:PreviewPresentation?=nil) {
        guard let view=view else{return}
        let current:PreviewPresentation?
        if let provider=presentationProvider {current=provider()} else {current=fallback}
        if let current=current {
            view.update(image:current.image,hdr:current.hdr,reference:current.reference,source:current.source,mode:current.mode,provisional:current.provisional)
        } else {view.clearImage()}
    }

    func select(_ preset:PreviewZoomGeometry.Preset) {view?.select(preset)}

    func step(inward:Bool) {
        guard let view else{return}
        let step:CGFloat=1.25
        view.zoom(by:inward ? step:1/step,at:CGPoint(x:view.bounds.midX,y:view.bounds.midY))
    }
    func attach(_ view:ZoomablePreviewView,role:PreviewPaneRole = .live) {
        if role == .live {self.view=view} else {referenceView=view}
        view.controller=self;view.role=role
    }
    func detach(_ view:ZoomablePreviewView) {
        if self.view===view {self.view=nil}
        if referenceView===view {referenceView=nil}
    }
    private var linkedPair:(ZoomablePreviewView,ZoomablePreviewView)? {
        guard let live=view,let reference=referenceView,let id=live.sourceID,id==reference.sourceID,
              live.canLink,reference.canLink,
              PreviewZoomGeometry.compatibleAspect(live.pixelSize,reference.pixelSize) else{return nil}
        return (live,reference)
    }
    /// Layout and raster changes align the reference from the authoritative
    /// live view. They never feed a stale reference transform into the editor.
    func geometryChanged(_ sender:ZoomablePreviewView) {
        guard let (live,reference)=linkedPair,sender===live || sender===reference else{return}
        reference.receive(live.linkedTransform)
    }
    /// Only a user gesture propagates in reverse. Receiving the transform
    /// directly updates AppKit geometry without emitting another gesture.
    func gestureChanged(_ sender:ZoomablePreviewView) {
        guard let (live,reference)=linkedPair else{return}
        if sender===live {reference.receive(live.linkedTransform)}
        else if sender===reference {live.receive(reference.linkedTransform)}
    }
    func zoomLimits(for sender:ZoomablePreviewView)->ClosedRange<CGFloat>? {
        guard let (live,reference)=linkedPair,sender===reference else{return nil}
        let factor=reference.fitMagnification/live.fitMagnification
        let limits=live.zoomLimits
        return limits.lowerBound*factor...limits.upperBound*factor
    }
    func selectLinkedPreset(_ preset:PreviewZoomGeometry.Preset,from sender:ZoomablePreviewView)->Bool {
        guard let (live,reference)=linkedPair,sender===reference else{return false}
        live.select(preset)
        return true
    }

}

final class ZoomablePreviewView:NSView {
    private let display=NSImageView()
    private var geometry=PreviewZoomGeometry()
    private var pixels=CGSize.zero
    private var source:UUID?
    private var provisional=false
    private(set) var displayMode:PhotoPreviewMode = .adjustments
    private static let sourceFadeKey="PhotoLab.sourceFade"
    private weak var sizingReference:NSImage?
    private var lastViewport=CGSize.zero
    private var lastBacking:CGFloat=0
    private var dragging=false
    weak var controller:PreviewZoomController?
    var role:PreviewPaneRole = .live
    var sourceID:UUID? {source}
    var pixelSize:CGSize {pixels}
    var canLink:Bool {pixels.width>0 && pixels.height>0 && bounds.width>0 && bounds.height>0 && display.image != nil}
    var fitMagnification:CGFloat {geometry.fitScale(pixels:pixels,viewport:bounds.size)*backing}
    var zoomLimits:ClosedRange<CGFloat> {geometry.zoomLimits(pixels:pixels,viewport:bounds.size,backing:backing)}
    var linkedTransform:PreviewZoomGeometry.LinkedTransform {geometry.linkedTransform(pixels:pixels,viewport:bounds.size,backing:backing)}
    func receive(_ transform:PreviewZoomGeometry.LinkedTransform) {
        guard linkedTransform != transform else{return}
        geometry.applyLinked(transform,pixels:pixels,viewport:bounds.size,backing:backing)
        refresh()
    }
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
        display.wantsLayer=true
        addSubview(display)
    }
    required init?(coder:NSCoder) {fatalError("init(coder:) has not been implemented")}
    override func hitTest(_ point:NSPoint)->NSView? {super.hitTest(point)==nil ? nil:self}
    func update(image:NSImage,hdr:Bool,reference:NSImage,source:UUID?,mode:PhotoPreviewMode = .adjustments,provisional:Bool=false) {
        let sourceChanged=self.source != source
        let modeChanged=displayMode != mode
        let fadeIn=sourceChanged && self.source != nil && source != nil &&
            display.image != nil && display.image !== image &&
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && window != nil
        if sourceChanged {
            // Never hold an outgoing raster. Only our dedicated opacity
            // animation may be canceled; AppKit owns all contents updates.
            display.layer?.removeAnimation(forKey:Self.sourceFadeKey)
            display.image=nil
            self.source=source;geometry.select(.fit)
        }
        displayMode=mode
        let sizeChanged=sizingReference !== reference
        let transform=(!sourceChanged && role == .live && (self.provisional || provisional) && canLink)
            ? linkedTransform:nil
        self.provisional=provisional
        if sizeChanged {
            if role == .reference {geometry.select(.fit)}
            sizingReference=reference
            let rep=reference.representations.filter{$0.pixelsWide>0 && $0.pixelsHigh>0}.max{a,b in a.pixelsWide*a.pixelsHigh < b.pixelsWide*b.pixelsHigh}
            let size=rep.map{CGSize(width:$0.pixelsWide,height:$0.pixelsHigh)} ?? reference.size
            if size.width>0,size.height>0 {
                pixels=size
                if let transform {geometry.applyLinked(transform,pixels:pixels,viewport:bounds.size,backing:backing)}
            }
        }
        if hdr {
            if display.preferredImageDynamicRange != .high {display.preferredImageDynamicRange = .high}
        } else if display.preferredImageDynamicRange != .standard {display.preferredImageDynamicRange = .standard}
        if display.image !== image || modeChanged {
            if !sourceChanged {display.layer?.removeAnimation(forKey:Self.sourceFadeKey)}
            if modeChanged {display.image=nil}
            display.image=image
            display.needsDisplay=true
            display.layer?.setNeedsDisplay()
        }
        if sourceChanged || sizeChanged {refresh();controller?.geometryChanged(self)}
        if fadeIn,let layer=display.layer {
            // Animate only opacity, not AppKit's NSImageView content layer.
            // Removing all animations could cancel an in-flight raster swap.
            let fade=CABasicAnimation(keyPath:"opacity")
            fade.fromValue=0;fade.toValue=1;fade.duration=0.15
            fade.timingFunction=CAMediaTimingFunction(name:.easeOut)
            layer.add(fade,forKey:Self.sourceFadeKey)
        }
    }
    func clearImage() {
        display.layer?.removeAnimation(forKey:Self.sourceFadeKey)
        display.image=nil
        source=nil;sizingReference=nil;pixels = .zero;provisional=false
        display.needsDisplay=true
        refresh()
    }
    func select(_ preset:PreviewZoomGeometry.Preset) {
        if controller?.selectLinkedPreset(preset,from:self)==true {return}
        geometry.select(preset);refresh();controller?.gestureChanged(self)
    }
    override func layout() {super.layout();if refresh(){controller?.geometryChanged(self)}}
    override func viewDidChangeBackingProperties() {super.viewDidChangeBackingProperties();if refresh(){controller?.geometryChanged(self)}}
    override func viewDidMoveToWindow() {super.viewDidMoveToWindow();refresh();controller?.geometryChanged(self)}
    override func viewWillMove(toWindow newWindow:NSWindow?) {
        if newWindow==nil {display.layer?.removeAnimation(forKey:Self.sourceFadeKey);controller?.detach(self)}
        super.viewWillMove(toWindow:newWindow)
    }
    @discardableResult private func refresh()->Bool {
        let viewport=bounds.size,scale=backing
        let frame=geometry.frame(pixels:pixels,viewport:viewport,backing:scale)
        let frameChanged=display.frame != frame
        let viewportChanged=lastViewport != viewport || lastBacking != scale
        if frameChanged {display.frame=frame}
        if frameChanged || viewportChanged {
            lastViewport=viewport;lastBacking=scale
            window?.invalidateCursorRects(for:self)
        }
        return viewportChanged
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
        pan(by:CGSize(width:event.deltaX,height:event.deltaY))
    }
    override func mouseUp(with event:NSEvent) {
        dragging=false
        if canPan {NSCursor.openHand.set()} else {NSCursor.arrow.set()}
        window?.invalidateCursorRects(for:self)
    }
    func pan(by delta:CGSize) {
        geometry.pan(by:delta,pixels:pixels,viewport:bounds.size,backing:backing)
        refresh();controller?.gestureChanged(self)
    }
    func zoom(by factor:CGFloat,at anchor:CGPoint) {
        geometry.zoom(by:factor,at:anchor,pixels:pixels,viewport:bounds.size,backing:backing,
                      limits:controller?.zoomLimits(for:self))
        refresh();controller?.gestureChanged(self)
    }
    private func zoom(_ factor:CGFloat,event:NSEvent) {zoom(by:factor,at:convert(event.locationInWindow,from:nil))}
    override func magnify(with event:NSEvent) {zoom(max(0.1,1+event.magnification),event:event)}
    override func scrollWheel(with event:NSEvent) {
        if !event.hasPreciseScrollingDeltas || event.modifierFlags.contains(.command) {
            zoom(exp(event.scrollingDeltaY*(event.hasPreciseScrollingDeltas ? 0.015:0.15)),event:event)
        } else {
            pan(by:CGSize(width:event.scrollingDeltaX,height:event.scrollingDeltaY))
        }
    }

}

struct ZoomablePreview:NSViewRepresentable,Equatable {
    let image:NSImage
    let reference:NSImage
    let hdr:Bool
    let source:UUID?
    let controller:PreviewZoomController
    var mode:PhotoPreviewMode = .adjustments
    var role:PreviewPaneRole = .live
    var provisional=false
    static func ==(lhs:Self,rhs:Self)->Bool {
        lhs.image===rhs.image && lhs.reference===rhs.reference && lhs.hdr==rhs.hdr &&
        lhs.source==rhs.source && lhs.controller===rhs.controller && lhs.mode==rhs.mode && lhs.role==rhs.role && lhs.provisional==rhs.provisional
    }
    func makeNSView(context:Context)->ZoomablePreviewView {
        let view=ZoomablePreviewView(frame:.zero)
        view.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        view.setContentCompressionResistancePriority(.defaultLow,for:.vertical)
        controller.attach(view,role:role)
        return view
    }
    func updateNSView(_ view:ZoomablePreviewView,context:Context) {
        controller.attach(view,role:role)
        if role == .live {controller.refresh(fallback:.init(image:image,reference:reference,hdr:hdr,source:source,mode:mode,provisional:provisional))}
        else {view.update(image:image,hdr:hdr,reference:reference,source:source,mode:mode,provisional:provisional)}
    }
    static func dismantleNSView(_ view:ZoomablePreviewView,coordinator:()) {view.controller?.detach(view)}
}
