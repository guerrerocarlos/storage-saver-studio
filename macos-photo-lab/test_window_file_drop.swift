import AppKit

@MainActor private final class FileDrag: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingLocation = NSPoint.zero
    var draggingSourceOperationMask: NSDragOperation = .copy
    var draggedImageLocation: NSPoint { draggingLocation }
    nonisolated var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    init(window: NSWindow) { draggingDestinationWindow = window }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?,
                                classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

private final class OriginalDelegate: NSObject, NSWindowDelegate {
    var askedToClose = false
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        askedToClose = true
        return false
    }
}

@main struct WindowFileDropTests {
    @MainActor static func main() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 400),
                              styleMask: .titled, backing: .buffered, defer: false)
        let original = OriginalDelegate()
        window.delegate = original
        let anchor = WindowFileDrop.Anchor(frame: .zero)
        window.contentView?.addSubview(anchor)
        let delegate = anchor.dropDelegate
        precondition(window.delegate === delegate && anchor.hitTest(.zero) == nil)
        precondition(window.delegate?.windowShouldClose?(window) == false && original.askedToClose)

        let drag = FileDrag(window: window)
        let files = [URL(fileURLWithPath: "/tmp/first.jpg"), URL(fileURLWithPath: "/tmp/second.CR3")]
        var received: [[URL]] = []
        var lastTarget: NSPoint?
        delegate.onTarget = { _, point in lastTarget = point }
        delegate.onDrop = { urls, destination, point, _ in
            precondition(destination === window && point == drag.draggingLocation)
            received.append(urls)
            return true
        }
        drag.draggingPasteboard.writeObjects(files.map { $0 as NSURL })
        for point in [NSPoint(x: 400, y: 390), NSPoint(x: 450, y: 200), NSPoint(x: 150, y: 20)] {
            drag.draggingLocation = point
            precondition(delegate.draggingEntered(drag) == .copy && lastTarget == point)
            precondition(delegate.prepareForDragOperation(drag))
            precondition(delegate.performDragOperation(drag) && lastTarget == nil)
        }
        precondition(received == [files, files, files])
        drag.draggingPasteboard.clearContents()
        drag.draggingPasteboard.writeObjects(["not a file" as NSString])
        precondition(delegate.draggingEntered(drag).isEmpty && !delegate.performDragOperation(drag))
        anchor.detach()
        precondition(window.delegate === original)
        print("Native window file drops, ordered batches, pointer pass-through and delegate restoration verified")
    }
}
