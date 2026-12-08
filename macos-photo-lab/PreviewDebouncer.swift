import Foundation

/// A trailing-edge render gate that also runs while AppKit is tracking a slider.
final class PreviewDebouncer {
    static let idleDelay:TimeInterval=0.3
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
