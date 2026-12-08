import AppKit

/// Draw only the slider's appearance; NSSliderCell still owns its native
/// geometry, keyboard/accessibility actions, and mouse tracking.
final class PhotoAdjustmentSliderCell:NSSliderCell {
    enum Palette:Equatable {
        case neutral,temperature,tint
        static func forTitle(_ title:String)->Self {
            switch title {
            case "Warmth offset","Temperature":return .temperature
            case "Tint offset","Tint":return .tint
            default:return .neutral
            }
        }
        var colors:(NSColor,NSColor) {
            switch self {
            case .neutral:return (NSColor(white:0.30,alpha:1),NSColor(white:0.56,alpha:1))
            case .temperature:return (NSColor(srgbRed:0.20,green:0.40,blue:0.78,alpha:1),NSColor(srgbRed:0.84,green:0.68,blue:0.22,alpha:1))
            case .tint:return (NSColor(srgbRed:0.26,green:0.66,blue:0.32,alpha:1),NSColor(srgbRed:0.73,green:0.30,blue:0.73,alpha:1))
            }
        }
    }
    var palette:Palette = .neutral
    private var gradientCache:(palette:Palette,enabled:Bool,gradient:NSGradient)?

    override func drawBar(inside rect:NSRect,flipped:Bool) {
        let height:CGFloat=2.5
        let track=NSRect(x:rect.minX,y:rect.midY-height/2,width:rect.width,height:height)
        let path=NSBezierPath(roundedRect:track,xRadius:height/2,yRadius:height/2)
        if gradientCache?.palette != palette || gradientCache?.enabled != isEnabled {
            let (start,end)=palette.colors
            let alpha:CGFloat=isEnabled ? 1:0.45
            if let gradient=NSGradient(starting:start.withAlphaComponent(alpha),ending:end.withAlphaComponent(alpha)) {
                gradientCache=(palette,isEnabled,gradient)
            }
        }
        gradientCache?.gradient.draw(in:path,angle:0)
    }

    override func drawKnob(_ knobRect:NSRect) {
        let diameter=min(12,knobRect.width,knobRect.height)
        let rect=NSRect(x:knobRect.midX-diameter/2,y:knobRect.midY-diameter/2,width:diameter,height:diameter)
        NSColor(white:isHighlighted ? 0.86:0.72,alpha:isEnabled ? 1:0.48).setFill()
        NSBezierPath(ovalIn:rect).fill()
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

/// Native slider whose initial click selects without jumping. A deliberate
/// drag on that same mouse-down still adjusts the slider continuously.
final class SelectableNSSlider:NSSlider {
    override class var cellClass:AnyClass? {
        get {PhotoAdjustmentSliderCell.self}
        set {}
    }
    func setPalette(for title:String) {
        guard let styled=cell as? PhotoAdjustmentSliderCell else{return}
        let palette=PhotoAdjustmentSliderCell.Palette.forTitle(title)
        if styled.palette != palette {styled.palette=palette;needsDisplay=true}
    }
    var didSelect:(()->Bool)?
    var didFinishTracking:(()->Void)?
    private(set) var isTrackingEdit=false
    private var selectionDragStart:NSPoint?
    private var dragOffset:CGFloat=0
    private var selectionDragActive=false

    override func mouseDown(with event:NSEvent) {
        selectionDragStart=nil;selectionDragActive=false
        isTrackingEdit=true
        if didSelect?() ?? true {
            defer {finishTracking()}
            super.mouseDown(with:event)
            return
        }
        let start=convert(event.locationInWindow,from:nil)
        selectionDragStart=start
        let knob=(cell as? NSSliderCell)?.knobRect(flipped:isFlipped) ?? .zero
        dragOffset=knob.contains(start) ? start.x-knob.midX:0
    }

    override func mouseDragged(with event:NSEvent) {
        guard let start=selectionDragStart else{super.mouseDragged(with:event);return}
        let point=convert(event.locationInWindow,from:nil)
        if !selectionDragActive {
            guard abs(point.x-start.x)>=2 else{return}
            selectionDragActive=true
        }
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
        if selectionDragStart != nil {
            selectionDragStart=nil;selectionDragActive=false
            finishTracking()
            return
        }
        super.mouseUp(with:event)
    }

    private func finishTracking() {
        isTrackingEdit=false
        didFinishTracking?()
    }
}
