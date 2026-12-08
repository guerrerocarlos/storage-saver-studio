import Foundation

@main struct ComparisonShortcutTests {
    static func main() {
        var shortcut=ComparisonShortcut()
        shortcut.keyDown()
        precondition(shortcut.showing)
        shortcut.keyUp()
        precondition(!shortcut.showing, "A tap must not latch comparison")
        shortcut.keyDown()
        shortcut.keyDown()
        precondition(shortcut.showing && shortcut.isPressed)
        shortcut.keyUp()
        precondition(!shortcut.showing, "Release must return to edits")
        shortcut.keyDown()
        shortcut.cancel()
        shortcut.keyUp()
        precondition(!shortcut.showing && !shortcut.isPressed, "Focus loss must cancel comparison")
        var hdr=HDRDisplayShortcut()
        precondition(hdr.effectiveDisplay(preferred:true))
        hdr.keyDown()
        hdr.keyDown()
        precondition(!hdr.effectiveDisplay(preferred:true) && !hdr.effectiveDisplay(preferred:false))
        shortcut.keyDown()
        hdr.keyUp()
        precondition(shortcut.showing && hdr.effectiveDisplay(preferred:true))
        precondition(!hdr.effectiveDisplay(preferred:false), "H release must not enable an already disabled preference")
        hdr.keyDown()
        hdr.cancel()
        precondition(!hdr.isPressed && hdr.effectiveDisplay(preferred:true))
        print("Momentary Space and H shortcuts, independent state, repeat, release and cancellation verified")
    }
}
