import Foundation
import AppKit

@main struct LatestPreviewTests {
    static func main() {
        var gate=LatestPreviewGate()
        gate.request()
        let first=gate.begin()!
        for _ in 0..<100 {
            gate.request()
            precondition(gate.begin()==nil,"Never start a second in-flight render")
        }
        let pending=gate.pending!
        precondition(gate.finish(first) == .intermediate,"Display completed frames during a drag")
        let final=gate.begin()!
        precondition(final==pending && gate.pending==nil)
        precondition(gate.finish(final) == .latest && gate.begin()==nil)

        gate.request()
        let previous=gate.begin()!
        gate.request()
        gate.useCachedFrame()
        precondition(gate.pending==nil && gate.begin()==nil)
        precondition(gate.finish(previous) == .discard,"A cached latest edit must not be overwritten")

        gate.request()
        let oldPhoto=gate.begin()!
        gate.invalidateSource()
        gate.request()
        let newPhoto=gate.pending!
        precondition(gate.begin()==nil)
        precondition(gate.finish(oldPhoto) == .discard,"Old-photo completions must not flash")
        precondition(gate.begin()==newPhoto && gate.finish(newPhoto) == .latest)

        // Simulate continuous model updates and worker completions while the
        // AppKit event-tracking run loop is active, just as a native slider is.
        var live=LatestPreviewGate()
        let worker=DispatchQueue(label:"test.latest-preview")
        var input=0,started:[Int]=[],displayed:[Int]=[]
        var active=0,maxActive=0
        func start() {
            guard let ticket=live.begin() else{return}
            let value=input
            started.append(value);active+=1;maxActive=max(active,maxActive)
            worker.asyncAfter(deadline:.now()+0.035) {
                RunLoop.main.perform(inModes:[.common,.eventTracking]) {
                    MainActor.assumeIsolated {
                        active-=1
                        if live.finish(ticket) != .discard {displayed.append(value)}
                        start()
                    }
                }
            }
        }
        let timer=Timer(timeInterval:0.01,repeats:true){timer in
            MainActor.assumeIsolated {
                input+=1
                live.request()
                start()
                if input==30 {timer.invalidate()}
            }
        }
        RunLoop.main.add(timer,forMode:.eventTracking)
        let deadline=Date().addingTimeInterval(2)
        while Date()<deadline && (input<30 || live.inFlight != nil || live.pending != nil) {
            _=RunLoop.main.run(mode:.eventTracking,before:Date().addingTimeInterval(0.05))
        }
        timer.invalidate()
        precondition(input==30 && displayed.last==30,"The exact final position must be rendered")
        precondition(displayed.count>1 && displayed.first!<30,"Frames must complete before mouse-up")
        precondition(maxActive==1 && started.count<30 && started==displayed,"Only latest pending input is rendered")
        print("Single-flight live rendering, intermediate frames during tracking, final value, cache barrier and source invalidation verified")
    }
}
