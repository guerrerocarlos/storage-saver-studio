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
        print("Momentary Space comparison, repeat, release and cancellation verified")
    }
}
