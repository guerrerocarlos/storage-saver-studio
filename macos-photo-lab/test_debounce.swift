import Foundation
import AppKit

@main struct DebounceTests {
    static func main() {
        let gate=PreviewDebouncer()
        var fires=0
        var rendering=false
        var lastChange=ProcessInfo.processInfo.systemUptime
        func change() {
            lastChange=ProcessInfo.processInfo.systemUptime
            gate.schedule {
                precondition(ProcessInfo.processInfo.systemUptime-lastChange>=0.09,"Render started before 100 ms of idle")
                fires+=1;rendering=true
            }
        }
        func wait(_ seconds:Double) {
            let until=Date().addingTimeInterval(seconds)
            while Date()<until {_=RunLoop.main.run(mode:.eventTracking,before:until)}
        }
        precondition(PreviewDebouncer.idleDelay==0.1)
        change();wait(0.03);change();wait(0.03);change()
        wait(0.06)
        precondition(fires==0 && !rendering,"Render indicator started before idle")
        wait(0.09)
        precondition(fires==1 && rendering,"Timer did not render once while tracking")
        change();gate.cancel();wait(0.15);precondition(fires==1)
        change();wait(0.03);change();wait(0.06);precondition(fires==1)
        wait(0.1);precondition(fires==2)
        print("100 ms trailing-edge render gate verified during AppKit event tracking")
    }
}
