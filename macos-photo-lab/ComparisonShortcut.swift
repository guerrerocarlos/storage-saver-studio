import Foundation

/// Momentary comparison: Space and the Eye control can be held independently.
struct ComparisonShortcut {
    private var keyboard=false,pointer=false
    var showing:Bool {keyboard || pointer}
    var isPressed:Bool {keyboard}

    mutating func keyDown() {keyboard=true}
    mutating func keyUp() {keyboard=false}
    mutating func pointerChanged(_ pressed:Bool) {pointer=pressed}
    mutating func cancel() {keyboard=false;pointer=false}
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
