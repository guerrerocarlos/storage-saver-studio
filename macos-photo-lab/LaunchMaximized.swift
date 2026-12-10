import AppKit
import SwiftUI

/// AppKit screen coordinates in points, along with the originating display.
/// Geometry is intentionally independent of SwiftUI window/scene restoration.
struct WindowDisplay: Equatable {
    let id: UInt32?
    let visibleFrame: CGRect

    init(id: UInt32?, visibleFrame: CGRect) {
        self.id=id;self.visibleFrame=visibleFrame
    }

    init(_ screen: NSScreen) {
        id=(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        visibleFrame=screen.visibleFrame
    }
}

struct WindowPlacement: Codable, Equatable {
    static let defaultsKey="normalWindowPlacement"
    let frame: CGRect
    let displayID: UInt32?
    let displayFrame: CGRect
    let desktopFrames: [CGRect]?

    init(frame: CGRect, display: WindowDisplay, desktopFrames: [CGRect]?=nil) {
        self.frame=frame;displayID=display.id;displayFrame=display.visibleFrame
        self.desktopFrames=desktopFrames
    }

    private static func valid(_ rect: CGRect)->Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite &&
        rect.width.isFinite && rect.height.isFinite && rect.width>0 && rect.height>0
    }

    static func read(_ defaults: UserDefaults)->Self? {
        guard let data=defaults.data(forKey:defaultsKey),
              let value=try? JSONDecoder().decode(Self.self,from:data),
              valid(value.frame),valid(value.displayFrame) else{return nil}
        return value
    }

    func save(_ defaults: UserDefaults) {
        guard Self.valid(frame),Self.valid(displayFrame),
              let data=try? JSONEncoder().encode(self), defaults.data(forKey:Self.defaultsKey) != data else{return}
        defaults.set(data,forKey:Self.defaultsKey)
    }

    /// Keep exact normal-window coordinates when the source display is
    /// unchanged. If a display was moved, resized or disconnected, retain
    /// its relative position and fit the window into an available desktop.
    static func restoredFrame(saved: Self?, displays: [WindowDisplay], preferred: WindowDisplay,
                              minimumSize: CGSize)->CGRect {
        guard let saved,valid(saved.frame),valid(saved.displayFrame) else{return preferred.visibleFrame}
        let sameDisplay=displays.first {display in
            if let id=saved.displayID {return display.id==id}
            return display.visibleFrame==saved.displayFrame
        }
        func intersectionArea(_ display: WindowDisplay)->CGFloat {
            let intersection=display.visibleFrame.intersection(saved.frame)
            return intersection.isNull ? 0:intersection.width*intersection.height
        }
        let overlapping=displays.max {intersectionArea($0)<intersectionArea($1)}
        let destination=sameDisplay ?? overlapping.flatMap{intersectionArea($0)>0 ? $0:nil} ?? preferred
        let bounds=destination.visibleFrame
        let width=min(bounds.width,max(saved.frame.width,minimumSize.width))
        let height=min(bounds.height,max(saved.frame.height,minimumSize.height))
        let currentFrames=displays.map(\.visibleFrame)
        let sameLayout=saved.desktopFrames.map { old in
            old.count==currentFrames.count && old.allSatisfy{currentFrames.contains($0)}
        } ?? bounds.contains(saved.frame)
        // Exact position, including an intentional straddle across displays,
        // is safe only when the saved title area is still on the same screen
        // and the relevant desktop arrangement has not changed.
        let title=CGRect(x:saved.frame.minX,y:saved.frame.maxY-32,width:saved.frame.width,height:32)
        let titleOverlap=title.intersection(bounds)
        if sameDisplay != nil && bounds==saved.displayFrame && (sameLayout || bounds.contains(saved.frame)) &&
           saved.frame.width>=minimumSize.width && saved.frame.height>=minimumSize.height &&
           !titleOverlap.isNull && titleOverlap.width>=min(160,saved.frame.width) && titleOverlap.height>=24 &&
           displays.contains(where:{$0.visibleFrame.intersects(saved.frame)}) {
            return saved.frame
        }
        // Relative top-left offset keeps the title near its previous position
        // even if the display's origin or height has changed.
        let x=bounds.minX+(saved.frame.minX-saved.displayFrame.minX)
        let y=bounds.maxY-(saved.displayFrame.maxY-saved.frame.maxY)-height
        return CGRect(x:min(max(x,bounds.minX),bounds.maxX-width),
                      y:min(max(y,bounds.minY),bounds.maxY-height),width:width,height:height)
    }
}

/// Restore once per newly opened window; persist only ordinary window frames.
/// SwiftUI's own scene restoration remains disabled so it cannot race this.
struct RememberWindowPlacement: NSViewRepresentable {
    final class Anchor:NSView {
        private weak var requestedWindow:NSWindow?
        private var observers:[NSObjectProtocol]=[]
        private var restored=false
        private var restoring=false
        private var transitioningFullScreen=false
        private var savePending:DispatchWorkItem?
        private let defaults:UserDefaults

        init(defaults:UserDefaults = .standard) {
            self.defaults=defaults
            super.init(frame:.zero)
        }
        required init?(coder:NSCoder) {fatalError("Programmatic window placement only")}

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard requestedWindow !== window else{return}
            if let previous=requestedWindow {save(previous)}
            detach()
            guard let window else{return}
            requestedWindow=window
            let center=NotificationCenter.default
            func observe(_ name:Notification.Name,object:Any?=nil,action:@escaping (Anchor,NSWindow)->Void) {
                observers.append(center.addObserver(forName:name,object:object ?? window,queue:.main) {[weak self,weak window] _ in
                    guard let self,let window,self.requestedWindow===window else{return}
                    action(self,window)
                })
            }
            observe(NSWindow.didBecomeKeyNotification) {$0.restore($1)}
            for name in [NSWindow.didMoveNotification,NSWindow.didResizeNotification,NSWindow.didChangeScreenNotification] {
                observe(name) {$0.scheduleSave($1)}
            }
            observe(NSWindow.willEnterFullScreenNotification) {anchor,window in
                anchor.save(window);anchor.transitioningFullScreen=true;anchor.savePending?.cancel()
            }
            observe(NSWindow.willExitFullScreenNotification) {anchor,_ in
                anchor.transitioningFullScreen=true;anchor.savePending?.cancel()
            }
            observe(NSWindow.didExitFullScreenNotification) {anchor,window in
                anchor.transitioningFullScreen=false;anchor.scheduleSave(window)
            }
            observe(NSWindow.willMiniaturizeNotification) {$0.save($1)}
            observe(NSWindow.willCloseNotification) {$0.save($1)}
            observe(NSApplication.willTerminateNotification,object:NSApp) {$0.save($1)}
            if window.isVisible {restore(window)}
        }

        private func restore(_ window:NSWindow) {
            guard !restored,!restoring else{return}
            restoring=true
            // Wait for SwiftUI's initial sizing to complete; do not save its
            // temporary launch frame before applying our own geometry.
            DispatchQueue.main.async {[weak self,weak window] in
                guard let self,let window,self.requestedWindow===window,!window.styleMask.contains(.fullScreen),
                      let screen=window.screen ?? NSScreen.main else{return}
                let preferred=WindowDisplay(screen)
                let frame=WindowPlacement.restoredFrame(saved:WindowPlacement.read(self.defaults),
                    displays:NSScreen.screens.map(WindowDisplay.init),preferred:preferred,minimumSize:window.minSize)
                window.setFrame(frame,display:true,animate:false)
                self.restoring=false;self.restored=true
                self.scheduleSave(window)
            }
        }

        private func scheduleSave(_ window:NSWindow) {
            guard restored,!transitioningFullScreen,!window.styleMask.contains(.fullScreen),!window.isMiniaturized else{return}
            savePending?.cancel()
            let work=DispatchWorkItem {[weak self,weak window] in
                guard let self,let window,self.requestedWindow===window else{return}
                self.save(window)
            }
            savePending=work
            DispatchQueue.main.asyncAfter(deadline:.now()+0.2,execute:work)
        }

        private func save(_ window:NSWindow) {
            savePending?.cancel();savePending=nil
            guard restored,!transitioningFullScreen,!window.styleMask.contains(.fullScreen),!window.isMiniaturized,
                  let screen=window.screen else{return}
            WindowPlacement(frame:window.frame,display:WindowDisplay(screen),desktopFrames:NSScreen.screens.map(\.visibleFrame)).save(defaults)
        }

        private func detach() {
            savePending?.cancel();savePending=nil
            for observer in observers {NotificationCenter.default.removeObserver(observer)}
            observers.removeAll()
            requestedWindow=nil;restored=false;restoring=false;transitioningFullScreen=false
        }
        override func hitTest(_ point:NSPoint)->NSView? {nil}
        deinit {detach()}
    }

    func makeNSView(context:Context)->Anchor {Anchor()}
    func updateNSView(_ view:Anchor,context:Context) {}
}
