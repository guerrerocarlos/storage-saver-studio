import Foundation
import AppKit

@main struct DebounceTests {
    static func main() {
        let gate=PreviewDebouncer()
        var fired:[Int]=[]
        var revision=0
        var lastChange=ProcessInfo.processInfo.systemUptime
        func change() {
            revision+=1
            let scheduled=revision
            lastChange=ProcessInfo.processInfo.systemUptime
            gate.schedule {
                let elapsed=ProcessInfo.processInfo.systemUptime-lastChange
                precondition(scheduled==revision,"A superseded change rendered")
                precondition(elapsed>=0.09,"Render started before 100 ms of idle (\(elapsed) s)")
                fired.append(scheduled)
            }
        }
        func track(for seconds:Double) {
            let until=Date().addingTimeInterval(seconds)
            while Date()<until {_=RunLoop.main.run(mode:.eventTracking,before:until)}
        }
        precondition(PreviewDebouncer.idleDelay==0.1)
        // Deliver a burst in one tracking event. Pumping the run loop between
        // changes can run past the requested wakeup on a busy host, making
        // a legitimate idle callback look premature. Check time at delivery.
        change();Thread.sleep(forTimeInterval:0.03);change()
        Thread.sleep(forTimeInterval:0.03);change()
        precondition(fired.isEmpty)
        track(for:0.25)
        precondition(fired==[3],"Expected only the last change while tracking")
        change();gate.cancel();track(for:0.15)
        precondition(fired==[3],"Cancelled change rendered")
        change();Thread.sleep(forTimeInterval:0.03);change()
        track(for:0.25)
        precondition(fired==[3,6],"Expected one render after rescheduling")
        print("100 ms trailing-edge render gate verified during AppKit event tracking")
    }
}
