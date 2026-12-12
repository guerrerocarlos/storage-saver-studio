import AppKit
import SwiftUI

/// Register the actual window for file URLs so an unregistered child view,
/// including controls and title-bar chrome, can fall back to the same importer.
struct WindowFileDrop: NSViewRepresentable {
    let onTarget: (NSWindow?, NSPoint?) -> Void
    let onDrop: ([URL], NSWindow, NSPoint, Bool) -> Bool

    func makeNSView(context: Context) -> Anchor { Anchor(frame: .zero) }

    func updateNSView(_ view: Anchor, context: Context) {
        view.dropDelegate.onTarget = onTarget
        view.dropDelegate.onDrop = onDrop
        view.attach()
    }

    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.detach() }

    final class Anchor: NSView {
        let dropDelegate = DropDelegate()
        private weak var registeredWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
        }

        func attach() {
            if registeredWindow !== window { detach() }
            guard let window, window.delegate !== dropDelegate else { return }
            dropDelegate.previous = window.delegate
            registeredWindow = window
            window.delegate = dropDelegate
            window.registerForDraggedTypes([.fileURL])
        }

        func detach() {
            if let registeredWindow, registeredWindow.delegate === dropDelegate {
                registeredWindow.unregisterDraggedTypes()
                registeredWindow.delegate = dropDelegate.previous
            }
            registeredWindow = nil
            dropDelegate.previous = nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    /// SwiftUI supplies the existing window delegate. Forward its selectors
    /// so window lifecycle, zoom and close behavior remain owned by SwiftUI.
    final class DropDelegate: NSObject, NSWindowDelegate, NSDraggingDestination {
        weak var previous: (any NSWindowDelegate)?
        var onTarget: ((NSWindow?, NSPoint?) -> Void)?
        var onDrop: (([URL], NSWindow, NSPoint, Bool) -> Bool)?

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || previous?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            if previous?.responds(to: selector) == true { return previous }
            return super.forwardingTarget(for: selector)
        }

        private func accepts(_ sender: NSDraggingInfo) -> Bool {
            sender.draggingSourceOperationMask.contains(.copy) &&
                sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        }

        func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

        func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard accepts(sender) else { onTarget?(nil, nil); return [] }
            onTarget?(sender.draggingDestinationWindow, sender.draggingLocation)
            return .copy
        }

        func draggingExited(_ sender: NSDraggingInfo?) { onTarget?(nil, nil) }

        func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { accepts(sender) }

        func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            onTarget?(nil, nil)
            guard accepts(sender), let window = sender.draggingDestinationWindow else { return false }
            let files = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true])?.compactMap { $0 as? URL } ?? []
            guard !files.isEmpty else { return false }
            return onDrop?(files, window, sender.draggingLocation, NSEvent.modifierFlags.contains(.option)) ?? false
        }
    }
}
