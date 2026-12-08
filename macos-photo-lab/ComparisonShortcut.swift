import Foundation

/// Momentary comparison: the original is visible only while Space is held.
struct ComparisonShortcut {
    private(set) var showing=false
    var isPressed:Bool {showing}

    mutating func keyDown() {showing=true}
    mutating func keyUp() {showing=false}
    mutating func cancel() {showing=false}
}
