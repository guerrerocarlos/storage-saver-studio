import Foundation

/// A trailing-edge render gate that also runs while AppKit is tracking a slider.
final class PreviewDebouncer {
    static let idleDelay:TimeInterval=0.1
    private var timer:Timer?
    func cancel() {
        timer?.invalidate()
        timer=nil
    }
    func schedule(delay:TimeInterval=PreviewDebouncer.idleDelay,action:@escaping()->Void) {
        cancel()
        if delay<=0 {action();return}
        let timer=Timer(timeInterval:delay,repeats:false){[weak self] fired in
            guard let self=self,self.timer===fired else{return}
            self.timer=nil
            action()
        }
        self.timer=timer
        RunLoop.main.add(timer,forMode:.common)
        RunLoop.main.add(timer,forMode:.eventTracking)
    }
    deinit {cancel()}
}

/// One in-flight live preview and at most one pending request (the newest).
/// An intermediate completion from the current photo is useful during a
/// continuous drag; a prior photo or superseded cached frame must never flash.
struct LatestPreviewGate {
    struct Ticket:Equatable {
        fileprivate let sourceEpoch:UInt64
        fileprivate let revision:UInt64
    }
    enum Completion:Equatable {case latest,intermediate,discard}
    private var sourceEpoch:UInt64=0
    private var revision:UInt64=0
    private var displayBarrier:UInt64=0
    private(set) var pending:Ticket?
    private(set) var inFlight:Ticket?

    mutating func request() {
        revision &+= 1
        pending=Ticket(sourceEpoch:sourceEpoch,revision:revision)
    }
    /// A matching cached frame already satisfies the newest request. Keep the
    /// worker occupied until it actually completes, but suppress older results.
    mutating func useCachedFrame() {
        displayBarrier=revision
        pending=nil
    }
    /// Source switch/removal invalidates old display results without allowing
    /// a second preview request to start while the worker is still occupied.
    mutating func invalidateSource() {
        sourceEpoch &+= 1
        pending=nil
        displayBarrier=revision
    }
    mutating func begin()->Ticket? {
        guard inFlight==nil,let next=pending else{return nil}
        pending=nil
        inFlight=next
        return next
    }
    mutating func finish(_ completed:Ticket)->Completion {
        guard inFlight==completed else{return .discard}
        inFlight=nil
        guard completed.sourceEpoch==sourceEpoch,completed.revision>=displayBarrier else{return .discard}
        return completed.revision==revision ? .latest:.intermediate
    }
}
