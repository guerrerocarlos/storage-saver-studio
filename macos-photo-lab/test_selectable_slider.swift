import AppKit

@main struct SliderDragTests {
    final class Receiver:NSObject {
        var changes=0
        @objc func changed(_ slider:NSSlider){changes+=1}
    }
    static func main() {
        _=NSApplication.shared
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:260,height:60),styleMask:[.titled],backing:.buffered,defer:false)
        let slider=SelectableNSSlider(value:0.5,minValue:0,maxValue:1,target:nil,action:nil)
        precondition(slider.cell is PhotoAdjustmentSliderCell,"Native slider must use the custom-drawn cell")
        slider.setPalette(for:"Warmth offset")
        precondition((slider.cell as? PhotoAdjustmentSliderCell)?.palette == .temperature)
        slider.setPalette(for:"Tint offset")
        precondition((slider.cell as? PhotoAdjustmentSliderCell)?.palette == .tint)
        slider.setPalette(for:"Exposure")
        precondition((slider.cell as? PhotoAdjustmentSliderCell)?.palette == .neutral)
        window.contentView?.addSubview(slider)
        slider.frame=NSRect(x:10,y:15,width:240,height:26)
        let receiver=Receiver()
        slider.target=receiver;slider.action=#selector(Receiver.changed(_:))
        var selected=false
        slider.didSelect={let previous=selected;selected=true;return previous}
        func event(_ type:NSEvent.EventType,_ x:CGFloat)->NSEvent {
            NSEvent.mouseEvent(with:type,location:slider.convert(NSPoint(x:x,y:13),to:nil),
                modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
        }
        slider.mouseDown(with:event(.leftMouseDown,20))
        slider.mouseUp(with:event(.leftMouseUp,20))
        precondition(selected && slider.doubleValue==0.5 && receiver.changes==0)
        selected=false
        slider.mouseDown(with:event(.leftMouseDown,20))
        slider.mouseDragged(with:event(.leftMouseDragged,180))
        precondition(selected && slider.doubleValue>0.6 && receiver.changes==1)
        slider.mouseUp(with:event(.leftMouseUp,180))
        print("Custom native slider cell, contextual track palettes, first-click selection and initial-click drag verified")
    }
}
