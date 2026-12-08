import Foundation

/// Bounded, session-local history. Record the state immediately before a change.
struct EditHistory<State: Equatable> {
    private struct Record {
        let state:State
        var time:TimeInterval
    }
    private var past:[Record]=[]
    private var future:[Record]=[]
    private var lastEdit:TimeInterval?
    var canUndo:Bool {!past.isEmpty}
    var canRedo:Bool {!future.isEmpty}
    var undoTime:TimeInterval? {past.last?.time}
    var redoTime:TimeInterval? {future.last?.time}
    mutating func discardRedo() {future.removeAll()}
    mutating func boundary() {lastEdit=nil}
    mutating func record(_ before:State,after:State,at time:TimeInterval,tracking:Bool=false) {
        guard before != after else{return}
        if lastEdit == nil || (!tracking && time-lastEdit! > 0.45) {
            past.append(Record(state:before,time:time))
            if past.count>100 {past.removeFirst(past.count-100)}
        } else if !past.isEmpty {past[past.count-1].time=time}
        future.removeAll()
        lastEdit=time
    }
    mutating func undo(current:State)->State? {
        boundary()
        guard let previous=past.popLast() else{return nil}
        future.append(Record(state:current,time:previous.time))
        return previous.state
    }
    mutating func redo(current:State)->State? {
        boundary()
        guard let next=future.popLast() else{return nil}
        past.append(Record(state:current,time:next.time))
        return next.state
    }
}


// Per-photo edits and carousel operations share the same monotonic clock.
// Undo prefers the most recent action; redo replays the oldest undone action.
enum HistoryOrdering {
    static func preferCarouselUndo(removal:TimeInterval?,edit:TimeInterval?)->Bool {
        guard let removal=removal else{return false}
        return edit.map{removal >= $0} ?? true
    }
    static func preferCarouselRedo(removal:TimeInterval?,edit:TimeInterval?)->Bool {
        guard let removal=removal else{return false}
        return edit.map{removal <= $0} ?? true
    }
}
