import Foundation

/// Momentary comparison: Space and the Eye control can be held independently.
struct ComparisonShortcut {
    enum Target {case original,reference}
    private var keyboard:Target?
    private var pointer=false
    var showing:Bool {keyboard != .reference && (keyboard == .original || pointer)}
    var showingReference:Bool {keyboard == .reference}
    var isPressed:Bool {keyboard != nil}

    mutating func keyDown(target:Target = .original) {keyboard=target}
    mutating func keyUp() {keyboard=nil}
    mutating func pointerChanged(_ pressed:Bool) {pointer=pressed}
    mutating func cancel() {keyboard=nil;pointer=false}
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
