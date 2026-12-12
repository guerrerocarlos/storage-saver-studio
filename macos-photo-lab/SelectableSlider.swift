import AppKit

/// Draw only the slider's appearance; NSSliderCell still owns native
/// geometry and keyboard/accessibility actions.
final class PhotoAdjustmentSliderCell:NSSliderCell {
    enum Palette:Equatable {
        case neutral,temperature,tint,saturation,vibrance
        case hueSaturation(Int),hueLuminance(Int),hueRotation(Int)

        static func forTitle(_ title:String,hueSector:Int?=nil)->Self {
            let sector=max(0,min(11,hueSector ?? 0))
            switch title {
            case "Warmth offset","Temperature":return .temperature
            case "Tint offset","Tint":return .tint
            case "Saturation":return .saturation
            case "Vibrance":return .vibrance
            case "Hue saturation":return .hueSaturation(sector)
            case "Hue luminance":return .hueLuminance(sector)
            case "Hue rotation":return .hueRotation(sector)
            default:return .neutral
            }
        }

        static var hueSectorColors: [NSColor] {
            (1...12).map { UITheme.native("hue.\($0).dot") }
        }

        var colors: [NSColor] {
            let prefix: String
            let count: Int
            switch self {
            case .neutral: (prefix, count) = ("slider.track", 2)
            case .temperature: (prefix, count) = ("slider.warmth", 2)
            case .tint: (prefix, count) = ("slider.tint", 2)
            case .saturation: (prefix, count) = ("slider.saturation", 3)
            case .vibrance: (prefix, count) = ("slider.vibrance", 3)
            case .hueSaturation(let sector): (prefix, count) = ("hue.\(sector+1).saturation", 4)
            case .hueLuminance(let sector): (prefix, count) = ("hue.\(sector+1).luminance", 3)
            case .hueRotation(let sector): (prefix, count) = ("hue.\(sector+1).rotation", 5)
            }
            return (1...count).map { UITheme.native("\(prefix).\($0)") }
        }
    }
    var palette:Palette = .neutral
    private var gradientCache:(palette:Palette,enabled:Bool,gradient:NSGradient)?

    func themeDidChange() { gradientCache = nil }

    override func drawBar(inside rect:NSRect,flipped:Bool) {
        let height:CGFloat=2.5
        let track=NSRect(x:rect.minX,y:rect.midY-height/2,width:rect.width,height:height)
        let path=NSBezierPath(roundedRect:track,xRadius:height/2,yRadius:height/2)
        if gradientCache?.palette != palette || gradientCache?.enabled != isEnabled {
            let alpha:CGFloat=isEnabled ? 1:0.45
            if let gradient=NSGradient(colors:palette.colors.map{$0.withAlphaComponent(alpha)}) {
                gradientCache=(palette,isEnabled,gradient)
            }
        }
        gradientCache?.gradient.draw(in:path,angle:0)
    }

    func thumbRect(for knobRect:NSRect)->NSRect {
        let bounds=controlView?.bounds ?? knobRect.insetBy(dx:-12,dy:-7)
        let width=min(24,bounds.width)
        let height=min(14,bounds.height)
        let x=min(max(knobRect.midX-width/2,bounds.minX),bounds.maxX-width)
        let y=min(max(knobRect.midY-height/2,bounds.minY),bounds.maxY-height)
        return NSRect(x:x,y:y,width:width,height:height)
    }

    override func drawKnob(_ knobRect:NSRect) {
        let rect=thumbRect(for:knobRect)
        UITheme.native(isHighlighted ? "slider.thumbTracking" : "slider.thumb")
            .withAlphaComponent(isEnabled ? 1 : 0.48).setFill()
        NSBezierPath(roundedRect:rect,xRadius:rect.height/2,yRadius:rect.height/2).fill()
    }
}

/// AppKit moves the thumb immediately. Coalesce only model updates to at most
/// one per frame, keeping the latest value and committing it on mouse-up.
final class SliderInputCoalescer {
    static let frameInterval:TimeInterval=1.0/60.0
    private let interval:TimeInterval
    private var lastDelivery:TimeInterval?
    private var pending:(value:Double,deliver:(Double)->Void)?
    private var timer:Timer?
    init(interval:TimeInterval=SliderInputCoalescer.frameInterval) {self.interval=interval}

    func submit(_ value:Double,deliver:@escaping(Double)->Void) {
        pending=(value,deliver)
        let now=ProcessInfo.processInfo.systemUptime
        let remaining=interval-(now-(lastDelivery ?? -.infinity))
        if remaining<=0 {deliverPending();return}
        guard timer==nil else{return}
        let timer=Timer(timeInterval:remaining,repeats:false){[weak self] _ in self?.deliverPending()}
        self.timer=timer
        RunLoop.main.add(timer,forMode:.common)
        RunLoop.main.add(timer,forMode:.eventTracking)
    }
    /// Used for live adjustment dragging: the first event also returns
    /// before any preview/model callback runs. Keep the identical frame cap.
    func submitDeferred(_ value:Double,deliver:@escaping(Double)->Void) {
        pending=(value,deliver)
        guard timer==nil else{return}
        let now=ProcessInfo.processInfo.systemUptime
        let remaining=max(0.001,interval-(now-(lastDelivery ?? -.infinity)))
        let timer=Timer(timeInterval:remaining,repeats:false){[weak self] _ in self?.deliverPending()}
        self.timer=timer
        RunLoop.main.add(timer,forMode:.common)
        RunLoop.main.add(timer,forMode:.eventTracking)
    }
    private func deliverPending() {
        timer?.invalidate();timer=nil
        guard let pending=pending else{return}
        self.pending=nil;lastDelivery=ProcessInfo.processInfo.systemUptime
        pending.deliver(pending.value)
    }
    func flush() {deliverPending();lastDelivery=nil}
    func cancel() {timer?.invalidate();timer=nil;pending=nil;lastDelivery=nil}
    deinit {cancel()}
}

/// Native slider with nonblocking mouse tracking. A first click selects
/// without jumping; a deliberate drag still edits. Do not enter NSSlider's
/// nested mouse-down tracking loop, which can postpone preview presentation
/// until release when the already-selected slider is dragged.
final class SelectableNSSlider:NSSlider {
    override func resetCursorRects() {super.resetCursorRects();if isEnabled {addCursorRect(bounds,cursor:.pointingHand)}}
    override class var cellClass:AnyClass? {
        get {PhotoAdjustmentSliderCell.self}
        set {}
    }
    private lazy var themeSubscription = UITheme.observe { [weak self] in
        (self?.cell as? PhotoAdjustmentSliderCell)?.themeDidChange()
        self?.needsDisplay = true
    }

    func setPalette(for title:String,hueSector:Int?=nil) {
        _ = themeSubscription
        guard let styled=cell as? PhotoAdjustmentSliderCell else{return}
        let palette=PhotoAdjustmentSliderCell.Palette.forTitle(title,hueSector:hueSector)
        if styled.palette != palette {styled.palette=palette;needsDisplay=true}
    }
    /// Diagnostic control: identical drawing and tracking, but no target,
    /// action, bindings, navigation callbacks or model-update coalescer.
    static func unboundTestSlider()->SelectableNSSlider {
        let slider=SelectableNSSlider(value:0.5,minValue:0,maxValue:1,target:nil,action:nil)
        slider.isContinuous=true;slider.controlSize = .small;slider.focusRingType = .none
        slider.setPalette(for:"Test slider")
        slider.setAccessibilityLabel("Test slider (no processing)")
        return slider
    }
    var didSelect:(()->Bool)?
    var didFinishTracking:(()->Void)?
    private(set) var isTrackingEdit=false
    private(set) var isScrollTracking=false
    /// Trackpad adjustment moves only the AppKit value; no target/action.
    func showScrollValue(_ value:Double) {
        isScrollTracking=true
        doubleValue=value
    }
    func endScrollTracking() {isScrollTracking=false}

    private var selectionDragStart:NSPoint?
    private var dragOffset:CGFloat=0
    private var selectionDragActive=false
    private var dragThreshold:CGFloat=2

    override func mouseDown(with event:NSEvent) {
        guard isEnabled else{return}
        selectionDragActive=false
        isTrackingEdit=true
        let alreadySelected=didSelect?() ?? true
        dragThreshold=alreadySelected ? 0.001:2
        let start=convert(event.locationInWindow,from:nil)
        selectionDragStart=start
        let knob=(cell as? NSSliderCell)?.knobRect(flipped:isFlipped) ?? .zero
        let visibleThumb=(cell as? PhotoAdjustmentSliderCell)?.thumbRect(for:knob) ?? knob
        let hitArea=knob.union(visibleThumb.insetBy(dx:-3,dy:-2))
        let beganOnKnob=hitArea.contains(start)
        dragOffset=beganOnKnob ? start.x-knob.midX:0
        cell?.isHighlighted=true;needsDisplay=true
        // Preserve normal selected-slider track clicks, without starting a
        // modal event loop. Clicking a newly selected row never jumps.
        if alreadySelected && !beganOnKnob {applyPosition(start)}
    }

    override func mouseDragged(with event:NSEvent) {
        guard let start=selectionDragStart,isTrackingEdit else{return}
        let point=convert(event.locationInWindow,from:nil)
        if !selectionDragActive {
            guard abs(point.x-start.x)>=dragThreshold else{return}
            selectionDragActive=true
        }
        applyPosition(point)
    }

    private func applyPosition(_ point:NSPoint) {
        let sliderCell=cell as? NSSliderCell
        let bar=sliderCell?.barRect(flipped:isFlipped) ?? bounds
        let knobWidth=sliderCell?.knobRect(flipped:isFlipped).width ?? 12
        let half=max(0,knobWidth/2)
        // The thumb's center travels inside the track edges.
        let track=bar.width>2*half ? bar:bounds
        let lower=track.minX+half,upper=track.maxX-half
        let fraction=min(1,max(0,(point.x-dragOffset-lower)/max(1,upper-lower)))
        let next=minValue+Double(fraction)*(maxValue-minValue)
        guard abs(next-doubleValue)>1e-12 else{return}
        doubleValue=next
        if let action=action {_=sendAction(action,to:target)}
    }

    override func mouseUp(with event:NSEvent) {
        guard let start=selectionDragStart,isTrackingEdit else{return}
        let point=convert(event.locationInWindow,from:nil)
        // Even if AppKit coalesces the final drag event, commit the exact
        // release position before flushing the model's coalescer.
        if selectionDragActive || abs(point.x-start.x)>=dragThreshold {applyPosition(point)}
        selectionDragStart=nil;selectionDragActive=false
        isTrackingEdit=false
        cell?.isHighlighted=false;needsDisplay=true
        didFinishTracking?()
    }

}

/// Trackpads report points, while a tilt wheel can report whole lines.
/// Some mouse drivers leave Shift-wheel on the vertical axis.
struct SliderScrollInput {
    let horizontal:Double
    let vertical:Double
    init(_ event:NSEvent) {
        let shiftWheel=event.modifierFlags.contains(.shift) && event.scrollingDeltaX==0
        let scale=event.hasPreciseScrollingDeltas ? 1.0:12.0
        horizontal=Double(shiftWheel ? event.scrollingDeltaY:event.scrollingDeltaX)*scale
        vertical=shiftWheel ? 0:Double(event.scrollingDeltaY)*scale
    }
    var isHorizontal:Bool {abs(horizontal)>abs(vertical)*1.2}
}

/// Accumulate trackpad deltas against the transient value rather than the
/// committed editor value (which stays unchanged until the gesture ends).
struct HorizontalSliderAccumulator {
    private(set) var value:Double
    let range:ClosedRange<Double>
    init(value:Double,range:ClosedRange<Double>) {self.value=value;self.range=range}
    mutating func advance(_ delta:Double)->Double {
        value=max(range.lowerBound,min(range.upperBound,value+delta*(range.upperBound-range.lowerBound)/550))
        return value
    }
}
