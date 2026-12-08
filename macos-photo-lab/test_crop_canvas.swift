import AppKit
import QuartzCore

@main struct CropCanvasTests {
    @MainActor static func main() {
        _=NSApplication.shared
        let image=NSImage(size:NSSize(width:600,height:400),flipped:false){rect in
            NSColor.blue.setFill();rect.fill()
            NSColor.red.setFill();CGRect(x:0,y:200,width:600,height:200).fill()
            return true
        }
        var start=CropSettings()
        start.setRect(CGRect(x:0.2,y:0.2,width:0.5,height:0.5))
        let canvas=NativeCropCanvas(frame:CGRect(x:0,y:0,width:600,height:400))
        canvas.configure(image:image,sourceSize:image.size,crop:start,grid:true,rotating:false)
        guard let photo=canvas.layer?.sublayers?.first,
              let cached=photo.contents else{preconditionFailure("No cached photo")}
        var publications:[CropSettings]=[],freeChanges=0
        canvas.onCropChange={publications.append($0)}
        canvas.onFreeResize={freeChanges+=1}
        canvas.beginDrag(at:CGPoint(x:0.7,y:0.7),shiftHeld:false)
        let time=ProcessInfo.processInfo.systemUptime
        for i in 1...120 {
            let delta=Double(i)/1200
            canvas.dragTo(CGPoint(x:0.7+delta,y:0.7+delta),shiftHeld:false)
        }
        let elapsed=ProcessInfo.processInfo.systemUptime-time
        precondition(abs(canvas.currentCrop.width/canvas.currentCrop.height-1)<1e-8)
        precondition(canvas.currentCrop.width>start.width)
        // When the pointer pauses mid-drag, the coalesced resolution data
        // still reaches SwiftUI without waiting for mouse-up.
        RunLoop.current.run(until:Date().addingTimeInterval(0.09))
        precondition(publications.last==canvas.currentCrop)
        // A stale SwiftUI binding update must not rewind the native overlay.
        let intermediate=canvas.currentCrop
        canvas.configure(image:image,sourceSize:image.size,crop:start,grid:true,rotating:false)
        precondition(canvas.currentCrop==intermediate)
        canvas.dragTo(CGPoint(x:0.87,y:0.81),shiftHeld:true)
        let free=canvas.currentCrop.width/canvas.currentCrop.height
        precondition(abs(free-1)>0.01)
        canvas.dragTo(CGPoint(x:0.9,y:0.84),shiftHeld:false)
        precondition(abs(canvas.currentCrop.width/canvas.currentCrop.height-free)<1e-8)
        canvas.endDrag()
        precondition(publications.last==canvas.currentCrop && freeChanges==1)
        precondition(publications.count<12,"Pointer events should not publish every geometry update")
        precondition((photo.contents as AnyObject?) === (cached as AnyObject),"Photo must not be decoded or replaced during crop dragging")
        precondition(canvas.layer?.sublayers?.count==5)
        print("120 immediate guide updates in \(Int(elapsed*1000)) ms; \(publications.count) SwiftUI updates, exact final crop and cached photo verified")
    }
}
