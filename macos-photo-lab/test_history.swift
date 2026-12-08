import Foundation

@main struct HistoryTests {
    static func main() {
        var history=EditHistory<Int>()
        history.record(0,after:1,at:0)
        history.record(1,after:2,at:1,tracking:true)
        history.record(2,after:3,at:2,tracking:true)
        history.boundary()
        history.record(3,after:4,at:2.1)
        precondition(history.undo(current:4)==3)
        precondition(history.undo(current:3)==0)
        precondition(!history.canUndo && history.canRedo)
        precondition(history.redo(current:0)==3)
        history.record(3,after:5,at:3)
        precondition(!history.canRedo)
        precondition(history.undo(current:5)==3)
        print("Undo/redo grouping, boundaries and redo invalidation verified")
    }
}
