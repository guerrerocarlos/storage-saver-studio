import Foundation

/// Coalesces rapid slider changes. JSON encoding and preferences writes run
/// on a utility queue; only the most recent pending snapshot is written.
final class SettingsWriter {
    struct Snapshot {
        let controls:Controls
        let advanced:AdvancedSettings
        let editTouched:Bool
        let curvesTouched:Bool
    }
    private let defaults:UserDefaults
    init(defaults:UserDefaults = .standard) {self.defaults=defaults}
    private let queue=DispatchQueue(label:"PhotoLab.settings",qos:.utility)
    private let lock=NSLock()
    private var pending:Snapshot?
    private var running=false

    func submit(_ snapshot:Snapshot) {
        lock.lock()
        pending=snapshot
        let start = !running
        if start {running=true}
        lock.unlock()
        if start {queue.async{self.drain()}}
    }
    private func drain() {
        while true {
            lock.lock()
            guard let snapshot=pending else {
                running=false;lock.unlock();return
            }
            pending=nil
            lock.unlock()
            var advanced=snapshot.advanced
            advanced.syncFavorites(hdrStrength:snapshot.controls.hdr)
            let encoder=JSONEncoder()
            if let data=try? encoder.encode(snapshot.controls) {defaults.set(data,forKey:"controls")}
            if let data=try? encoder.encode(advanced) {defaults.set(data,forKey:"advanced")}
            defaults.set(snapshot.editTouched,forKey:"editTouched")
            defaults.set(snapshot.curvesTouched,forKey:"curvesTouched")
        }
    }
    func flush() {queue.sync {}}
}
