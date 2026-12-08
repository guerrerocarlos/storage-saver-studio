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
        let session=CropDraftSession()
        session.commit(start);session.canvas=canvas
        var publications:[CropSettings]=[],commits:[CropSettings]=[],freeChanges=0
        canvas.onLiveCropChange={publications.append($0);session.live.update($0)}
        canvas.onCropChange={commits.append($0);session.commit($0)}
        canvas.onFreeResize={freeChanges+=1}
        precondition(CropKeyCommands.isApply(keyCode:36,modifiers:[],editingText:false))
        precondition(CropKeyCommands.isApply(keyCode:76,modifiers:[.numericPad],editingText:false))
        precondition(!CropKeyCommands.isApply(keyCode:36,modifiers:[.command],editingText:false))
        precondition(!CropKeyCommands.isApply(keyCode:36,modifiers:[],editingText:true))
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
        precondition(publications.last==canvas.currentCrop && session.live.crop==canvas.currentCrop)
        precondition(commits.isEmpty && session.draft==start,"The editor draft must not update while dragging")
        // A stale SwiftUI binding update must not rewind the native overlay.
        let intermediate=canvas.currentCrop
        canvas.configure(image:image,sourceSize:image.size,crop:start,grid:true,rotating:false)
        precondition(canvas.currentCrop==intermediate)
        canvas.dragTo(CGPoint(x:0.87,y:0.81),shiftHeld:true)
        let free=canvas.currentCrop.width/canvas.currentCrop.height
        precondition(abs(free-1)>0.01)
        canvas.dragTo(CGPoint(x:0.9,y:0.84),shiftHeld:false)
        precondition(abs(canvas.currentCrop.width/canvas.currentCrop.height-free)<1e-8)
        // Return/Enter can read the precise native state even before the
        // throttled live dimensions or the mouse-up commit are delivered.
        precondition(session.currentCrop==canvas.currentCrop && session.draft==start)
        canvas.endDrag()
        precondition(publications.last==canvas.currentCrop && freeChanges==1)
        precondition(commits==[canvas.currentCrop] && session.draft==canvas.currentCrop)
        precondition(publications.count<12,"Pointer events should not publish every geometry update")
        precondition((photo.contents as AnyObject?) === (cached as AnyObject),"Photo must not be decoded or replaced during crop dragging")
        precondition(canvas.layer?.sublayers?.count==33)
        precondition(canvas.layer?.sublayers?.contains(where:{$0 is CAShapeLayer})==false)
        print("120 immediate guide updates in \(Int(elapsed*1000)) ms; \(publications.count) isolated readout updates, one draft commit, exact Enter crop and cached photo verified")
    }
}
