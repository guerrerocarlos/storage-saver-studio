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
        slider.setPalette(for:"Saturation")
        precondition((slider.cell as? PhotoAdjustmentSliderCell)?.palette == .saturation)
        slider.setPalette(for:"Vibrance")
        precondition((slider.cell as? PhotoAdjustmentSliderCell)?.palette == .vibrance)
        let swatches=PhotoAdjustmentSliderCell.Palette.hueSectorColors
        precondition(swatches.count==12 && Set(swatches).count==12)
        for sector in 0..<12 {
            precondition(swatches[sector]==PhotoAdjustmentSliderCell.Palette.hueSaturation(sector).colors.last,
                         "Hue selector must match the OKLab sector's saturation track")
            slider.setPalette(for:"Hue rotation",hueSector:sector)
            let palette=(slider.cell as? PhotoAdjustmentSliderCell)?.palette
            precondition(palette == .hueRotation(sector) && palette?.colors.count==5)
            precondition(PhotoAdjustmentSliderCell.Palette.hueSaturation(sector).colors.count==4)
            precondition(PhotoAdjustmentSliderCell.Palette.hueLuminance(sector).colors.count==3)
        }
        precondition(PhotoAdjustmentSliderCell.Palette.hueRotation(0).colors != PhotoAdjustmentSliderCell.Palette.hueRotation(6).colors)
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
        var finished=0;slider.didFinishTracking={finished+=1}
        slider.mouseDown(with:event(.leftMouseDown,20))
        precondition(slider.isTrackingEdit)
        slider.mouseUp(with:event(.leftMouseUp,20))
        precondition(selected && slider.doubleValue==0.5 && receiver.changes==0 && !slider.isTrackingEdit && finished==1)
        selected=false
        slider.mouseDown(with:event(.leftMouseDown,20))
        slider.mouseDragged(with:event(.leftMouseDragged,180))
        precondition(selected && slider.doubleValue>0.6 && receiver.changes==1)
        slider.mouseUp(with:event(.leftMouseUp,180))
        precondition(!slider.isTrackingEdit && finished==2)
        let gate=SliderInputCoalescer(interval:0.05)
        var values:[Double]=[]
        for i in 0..<100 {gate.submit(Double(i)){values.append($0)}}
        precondition(values==[0],"Rapid input should not synchronously publish every event")
        gate.flush()
        precondition(values==[0,99],"Mouse-up must synchronously commit the final edit")
        gate.submit(100){values.append($0)}
        gate.submit(101){values.append($0)}
        let until=Date().addingTimeInterval(0.10)
        while Date()<until {_=RunLoop.main.run(mode:.eventTracking,before:until)}
        precondition(values==[0,99,100,101],"Trailing value must publish during native tracking")
        gate.cancel()
        print("Custom slider style, first-click drag and coalesced model updates with exact final value verified")
    }
}
