import AppKit
import SwiftUI

/// Fill the current desktop’s available area once per newly opened window,
/// without creating a full-screen Space or hiding the menu bar and Dock.
struct LaunchMaximized: NSViewRepresentable {
    final class Anchor:NSView {
        private weak var requestedWindow:NSWindow?
        private var observer:NSObjectProtocol?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer=observer {NotificationCenter.default.removeObserver(observer);self.observer=nil}
            guard let window=window,requestedWindow !== window else{return}
            if window.isVisible {request(window)}
            else {
                observer=NotificationCenter.default.addObserver(forName:NSWindow.didBecomeKeyNotification,object:window,queue:.main){[weak self,weak window] _ in
                    guard let window=window else{return}
                    self?.request(window)
                }
            }
        }
        private func request(_ window:NSWindow) {
            guard requestedWindow !== window else{return}
            requestedWindow=window
            if let observer=observer {NotificationCenter.default.removeObserver(observer);self.observer=nil}
            DispatchQueue.main.async {[weak self,weak window] in
                guard let self=self,let window=window,self.window===window,
                      !window.styleMask.contains(.fullScreen),
                      let screen=window.screen ?? NSScreen.main else{return}
                window.setFrame(screen.visibleFrame,display:true,animate:false)
            }
        }
        override func hitTest(_ point:NSPoint)->NSView? {nil}
        deinit {if let observer=observer {NotificationCenter.default.removeObserver(observer)}}
    }
    func makeNSView(context:Context)->Anchor {Anchor(frame:.zero)}
    func updateNSView(_ view:Anchor,context:Context) {}
}
