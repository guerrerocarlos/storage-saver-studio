import Foundation

@main struct HistoryTests {
    static func main() {
        var history=EditHistory<Int>()
        history.record(0,after:1,at:0)
        history.record(1,after:2,at:1,tracking:true)
        history.record(2,after:3,at:2,tracking:true)
        precondition(history.undoTime==2, "Grouped edit keeps the most recent action time")
        history.boundary()
        history.record(3,after:4,at:2.1)
        precondition(history.undoTime==2.1)
        precondition(HistoryOrdering.preferCarouselUndo(removal:3,edit:history.undoTime))
        precondition(!HistoryOrdering.preferCarouselUndo(removal:1,edit:history.undoTime))
        precondition(history.undo(current:4)==3)
        precondition(history.redoTime==2.1 && history.undoTime==2)
        precondition(HistoryOrdering.preferCarouselRedo(removal:1.5,edit:history.redoTime))
        precondition(!HistoryOrdering.preferCarouselRedo(removal:3,edit:history.redoTime))
        precondition(history.undo(current:3)==0)
        precondition(!history.canUndo && history.canRedo)
        precondition(history.redo(current:0)==3)
        history.record(3,after:5,at:3)
        precondition(!history.canRedo)
        precondition(history.undo(current:5)==3)
        print("Undo/redo grouping, boundaries and redo invalidation verified")
    }
}
