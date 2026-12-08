import Foundation

/// Bounded, session-local history. Record the state immediately before a change.
struct EditHistory<State: Equatable> {
    private var past:[State]=[]
    private var future:[State]=[]
    private var lastEdit:TimeInterval?
    var canUndo:Bool {!past.isEmpty}
    var canRedo:Bool {!future.isEmpty}
    mutating func boundary() {lastEdit=nil}
    mutating func record(_ before:State,after:State,at time:TimeInterval,tracking:Bool=false) {
        guard before != after else{return}
        if lastEdit == nil || (!tracking && time-lastEdit! > 0.45) {
            past.append(before)
            if past.count>100 {past.removeFirst(past.count-100)}
        }
        future.removeAll()
        lastEdit=time
    }
    mutating func undo(current:State)->State? {
        boundary()
        guard let previous=past.popLast() else{return nil}
        future.append(current)
        return previous
    }
    mutating func redo(current:State)->State? {
        boundary()
        guard let next=future.popLast() else{return nil}
        past.append(current)
        return next
    }
}
