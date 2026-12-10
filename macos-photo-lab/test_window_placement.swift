import AppKit

@main struct WindowPlacementTests {
    static func main() throws {
        let primary=WindowDisplay(id:1,visibleFrame:CGRect(x:0,y:24,width:1440,height:850))
        let external=WindowDisplay(id:2,visibleFrame:CGRect(x:-1920,y:0,width:1920,height:1056))
        let minimum=CGSize(width:1100,height:620)
        func restore(_ saved:WindowPlacement?,_ screens:[WindowDisplay]=[primary,external])->CGRect {
            WindowPlacement.restoredFrame(saved:saved,displays:screens,preferred:primary,minimumSize:minimum)
        }
        precondition(restore(nil)==primary.visibleFrame)
        let last=CGRect(x:-1690,y:120,width:1250,height:790)
        let placement=WindowPlacement(frame:last,display:external,desktopFrames:[primary.visibleFrame,external.visibleFrame])
        precondition(restore(placement)==last)
        let moved=WindowDisplay(id:2,visibleFrame:CGRect(x:1440,y:180,width:1920,height:1056))
        precondition(restore(placement,[primary,moved])==CGRect(x:1670,y:300,width:1250,height:790))
        let disconnected=restore(placement,[primary])
        precondition(primary.visibleFrame.contains(disconnected) && disconnected.size==last.size)
        let small=WindowDisplay(id:2,visibleFrame:CGRect(x:1440,y:0,width:1100,height:650))
        let resized=restore(placement,[primary,small])
        precondition(resized==small.visibleFrame)
        let straddling=CGRect(x:1200,y:100,width:1200,height:700)
        let right=WindowDisplay(id:3,visibleFrame:CGRect(x:1440,y:24,width:1440,height:850))
        let across=WindowPlacement(frame:straddling,display:primary,desktopFrames:[primary.visibleFrame,right.visibleFrame])
        precondition(restore(across,[primary,right])==straddling)
        precondition(primary.visibleFrame.contains(restore(across,[primary])))
        let invalid=WindowPlacement(frame:CGRect(x:0,y:0,width:0,height:700),display:primary)
        precondition(restore(invalid)==primary.visibleFrame)
        let suite="SSS.WindowPlacementTest."+UUID().uuidString
        let preferences=UserDefaults(suiteName:suite)!
        defer{preferences.removePersistentDomain(forName:suite)}
        precondition(WindowPlacement.read(preferences)==nil)
        placement.save(preferences)
        precondition(WindowPlacement.read(preferences)==placement)
        invalid.save(preferences)
        precondition(WindowPlacement.read(preferences)==placement)
        print("Exact window geometry, first-launch fallback, display rearrangement/disconnection, straddling and persistence verified")
        if ProcessInfo.processInfo.environment["SSS_HEADLESS_CI"] != "1" {
            _=NSApplication.shared
            guard let screen=NSScreen.main else{return}
            let display=WindowDisplay(screen),bounds=display.visibleFrame
            let target=CGRect(x:bounds.minX+40,y:bounds.minY+50,width:min(900,bounds.width-80),height:min(600,bounds.height-100))
            WindowPlacement(frame:target,display:display,desktopFrames:NSScreen.screens.map(\.visibleFrame)).save(preferences)
            func wait(_ seconds:Double=0.3) {RunLoop.main.run(until:Date().addingTimeInterval(seconds))}
            func window()->NSWindow {
                let window=NSWindow(contentRect:CGRect(x:bounds.minX+20,y:bounds.minY+20,width:450,height:300),
                    styleMask:[.titled,.resizable,.closable],backing:.buffered,defer:false,screen:screen)
                window.isReleasedWhenClosed=false
                window.contentView?.addSubview(RememberWindowPlacement.Anchor(defaults:preferences))
                window.orderFrontRegardless()
                NotificationCenter.default.post(name:NSWindow.didBecomeKeyNotification,object:window)
                wait()
                return window
            }
            let first=window()
            precondition(first.frame==target,"The actual window must restore the saved frame")
            let next=target.offsetBy(dx:18,dy:24).insetBy(dx:15,dy:10)
            first.setFrame(next,display:false)
            // Close before the debounced save would have fired.
            first.close()
            let captured=WindowPlacement.read(preferences)
            precondition(captured?.frame==next,"Close must flush the latest move and resize")
            let second=window()
            precondition(second.frame==next)
            NotificationCenter.default.post(name:NSWindow.willEnterFullScreenNotification,object:second)
            second.setFrame(bounds,display:false)
            wait()
            precondition(WindowPlacement.read(preferences)?.frame==next,"Presentation must not overwrite the normal placement")
            second.close()
            precondition(WindowPlacement.read(preferences)?.frame==next)
            let third=window()
            precondition(third.frame==next)
            third.close()
            print("Native window restoration, immediate close flush and full-screen transition isolation verified")
        }
    }
}
