import AppKit

/// Native slider whose initial click selects without jumping. A deliberate
/// drag on that same mouse-down still adjusts the slider continuously.
final class SelectableNSSlider:NSSlider {
    var didSelect:(()->Bool)?
    private var selectionDragStart:NSPoint?
    private var dragOffset:CGFloat=0
    private var selectionDragActive=false

    override func mouseDown(with event:NSEvent) {
        selectionDragStart=nil;selectionDragActive=false
        if didSelect?() ?? true {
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
            return
        }
        super.mouseUp(with:event)
    }
}
