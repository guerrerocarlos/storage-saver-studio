import Foundation

/// Momentary comparison: the original is visible only while Space is held.
struct ComparisonShortcut {
    private(set) var showing=false
    var isPressed:Bool {showing}

    mutating func keyDown() {showing=true}
    mutating func keyUp() {showing=false}
    mutating func cancel() {showing=false}
}


// H temporarily suppresses display HDR, without changing the user's preference.
struct HDRDisplayShortcut {
    private var held=ComparisonShortcut()
    var isPressed:Bool {held.isPressed}
    func effectiveDisplay(preferred:Bool)->Bool {preferred && !isPressed}

    mutating func keyDown() {held.keyDown()}
    mutating func keyUp() {held.keyUp()}
    mutating func cancel() {held.cancel()}
}
