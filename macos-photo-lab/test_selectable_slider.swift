import AppKit

@main struct SliderDragTests {
    final class Receiver:NSObject {
        var changes=0
        var onChange:((Double)->Void)?
        @objc func changed(_ slider:NSSlider){changes+=1;onChange?(slider.doubleValue)}
    }
    static func main() {
        _=NSApplication.shared
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:260,height:60),styleMask:[.titled],backing:.buffered,defer:false)
        let test=SelectableNSSlider.unboundTestSlider()
        window.contentView?.addSubview(test)
        test.frame=NSRect(x:10,y:15,width:240,height:26)
        precondition(test.target==nil && test.action==nil && test.didSelect==nil && test.didFinishTracking==nil)
        func testEvent(_ type:NSEvent.EventType,_ x:CGFloat)->NSEvent {
            NSEvent.mouseEvent(with:type,location:test.convert(NSPoint(x:x,y:13),to:nil),
                modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
        }
        test.mouseDown(with:testEvent(.leftMouseDown,120))
        test.mouseDragged(with:testEvent(.leftMouseDragged,220))
        precondition(test.isTrackingEdit && test.doubleValue>0.8)
        test.mouseDragged(with:testEvent(.leftMouseDragged,20))
        precondition(test.doubleValue<0.2)
        test.mouseUp(with:testEvent(.leftMouseUp,210))
        precondition(!test.isTrackingEdit && test.doubleValue>0.8)
        func wheel(_ units:CGScrollEventUnit,_ x:Int32,_ y:Int32,shift:Bool=false)->SliderScrollInput {
            let packet=CGEvent(scrollWheelEvent2Source:nil,units:units,wheelCount:2,wheel1:y,wheel2:x,wheel3:0)!
            packet.flags=shift ? .maskShift:[]
            return SliderScrollInput(NSEvent(cgEvent:packet)!)
        }
        let discrete=wheel(.line,2,0),precise=wheel(.pixel,24,0)
        precondition(discrete.isHorizontal && discrete.horizontal==24 && precise.horizontal==24)
        precondition(wheel(.line,0,-1,shift:true).horizontal == -12)
        precondition(!wheel(.line,0,3).isHorizontal && !wheel(.pixel,4,20).isHorizontal)
        print("Horizontal tilt wheel, Shift-wheel and trackpad deltas verified without consuming vertical scroll")
        var scroll=HorizontalSliderAccumulator(value:0.5,range:0...1)
        for _ in 0..<55 {test.showScrollValue(scroll.advance(1))}
        precondition(test.isScrollTracking && abs(test.doubleValue-0.6)<1e-10 && test.action==nil)
        test.showScrollValue(scroll.advance(1000))
        precondition(test.doubleValue==1)
        test.showScrollValue(scroll.advance(-55))
        precondition(abs(test.doubleValue-0.9)<1e-10)
        test.endScrollTracking();precondition(!test.isScrollTracking)
        test.removeFromSuperview()
        print("Unbound diagnostic slider tracks immediately without action or model callbacks")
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
        let deferred=SliderInputCoalescer(interval:0.05)
        var delivered:[Double]=[]
        for i in 0..<100 {deferred.submitDeferred(Double(i)){delivered.append($0)}}
        precondition(delivered.isEmpty,"Dragging must return before calling any draft work")
        deferred.flush()
        precondition(delivered==[99],"Always flush the precise final pointer value")
        deferred.submitDeferred(101){delivered.append($0)}
        let draftDeadline=Date().addingTimeInterval(0.10)
        while Date()<draftDeadline {_=RunLoop.main.run(mode:.eventTracking,before:draftDeadline)}
        precondition(delivered==[99,101],"Draft must deliver while mouse tracking continues")
        deferred.cancel()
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
        // Exercise the already-selected slider path too. Previously this
        // entered NSSlider's blocking mouseDown tracking loop; completed
        // previews could not be reliably presented until release.
        let preview=ZoomablePreviewView(frame:CGRect(x:0,y:0,width:180,height:100))
        let previewController=PreviewZoomController()
        previewController.attach(preview)
        let reference=NSImage(size:NSSize(width:180,height:100))
        let id=UUID()
        var live=LatestPreviewGate()
        var latest=slider.doubleValue,displayed:[Double]=[]
        var concurrent=0,maxConcurrent=0
        let worker=DispatchQueue(label:"test.native-slider-preview")
        let input=SliderInputCoalescer()
        func startPreview() {
            guard let ticket=live.begin() else{return}
            let value=latest
            concurrent+=1;maxConcurrent=max(maxConcurrent,concurrent)
            worker.asyncAfter(deadline:.now()+0.025) {
                RunLoop.main.perform(inModes:[.common,.eventTracking]) {
                    MainActor.assumeIsolated {
                        concurrent-=1
                        if live.finish(ticket) != .discard {
                            let frame=NSImage(size:NSSize(width:180,height:100))
                            preview.update(image:frame,hdr:false,reference:reference,source:id)
                            displayed.append(value)
                        }
                        startPreview()
                    }
                }
            }
        }
        receiver.onChange={value in
            input.submit(value){next in
                latest=next;live.request();startPreview()
            }
        }
        slider.didFinishTracking={input.flush();finished+=1}
        func pump(_ seconds:Double) {
            let deadline=Date().addingTimeInterval(seconds)
            while Date()<deadline {_=RunLoop.main.run(mode:.default,before:deadline)}
        }
        precondition(selected)
        let knob=(slider.cell as! NSSliderCell).knobRect(flipped:slider.isFlipped)
        let thumb=(slider.cell as! PhotoAdjustmentSliderCell).thumbRect(for:knob)
        precondition(thumb.width==24 && thumb.height==14)
        let beforeGrab=slider.doubleValue
        slider.mouseDown(with:event(.leftMouseDown,thumb.maxX+1))
        precondition(slider.doubleValue==beforeGrab,"Grabbing the padded thumb edge must not jump the value")
        precondition(slider.isTrackingEdit,"Selected slider mouseDown must return without mouseUp")
        for x in stride(from:160,through:40,by:-10) {
            slider.mouseDragged(with:event(.leftMouseDragged,CGFloat(x)))
            pump(0.025)
        }
        precondition(slider.isTrackingEdit && displayed.count>1 && preview.displayImage != nil,
                     "Native selected-slider drag must present multiple previews before mouse-up")
        slider.mouseUp(with:event(.leftMouseUp,25))
        let exact=slider.doubleValue
        let finalDeadline=Date().addingTimeInterval(1)
        while Date()<finalDeadline && (live.inFlight != nil || live.pending != nil) {pump(0.01)}
        precondition(!slider.isTrackingEdit && finished==3 && maxConcurrent==1)
        precondition(displayed.last==exact && latest==exact && live.inFlight==nil && live.pending==nil,
                     "The final mouse-up position must be rendered exactly")
        receiver.onChange=nil;input.cancel()
        print("Nonblocking selected-slider dragging presents intermediate native frames and renders the exact final position")
        print("Custom slider style, first-click drag and coalesced model updates with exact final value verified")
    }
}
