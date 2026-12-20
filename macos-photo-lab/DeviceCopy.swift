import AppKit
import Combine

/// Image Capture can fail to call its completion block when a phone locks.
/// A task group would still wait for that child. Resolve exactly once and
/// cancel the underlying request if the timeout or Stop wins the race.
final class DeviceDownload: @unchecked Sendable {
    typealias Completion = (Result<String, Error>) -> Void
    typealias Start = (@escaping Completion) -> Progress?
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Error>?
    private var progress: Progress?
    private var timer: Task<Void, Never>?
    private var cancelled = false

    static func run(timeout: Duration, inactivity: Bool = false, start: @escaping Start) async throws -> String {
        let request = DeviceDownload()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                request.begin(continuation, timeout: timeout, inactivity: inactivity, start: start)
            }
        } onCancel: {
            request.finish(.failure(CancellationError()), cancel: true)
        }
    }

    private func begin(_ waiter: CheckedContinuation<String, Error>, timeout: Duration, inactivity: Bool, start: @escaping Start) {
        lock.lock()
        if cancelled { lock.unlock(); waiter.resume(throwing: CancellationError()); return }
        continuation = waiter
        timer = Task.detached { [weak self] in
            var previous: Int64 = 0
            while true {
                do { try await Task.sleep(for: timeout) } catch { return }
                guard let self else { return }
                let handle = lock.withLock { self.progress }
                if inactivity, let units = handle?.completedUnitCount, units > previous {
                    previous = units
                    continue
                }
                finish(.failure(URLError(.timedOut)), cancel: true)
                return
            }
        }
        lock.unlock()
        // A driver can also stall before returning its Progress.
        DispatchQueue.global(qos: .utility).async { [self] in
            guard lock.withLock({ continuation != nil }) else { return }
            let handle = start { [weak self] in self?.finish($0) }
            lock.lock()
            if continuation != nil { progress = handle }
            let shouldCancel = cancelled
            lock.unlock()
            if shouldCancel { handle?.cancel() }
        }
    }

    private func finish(_ result: Result<String, Error>, cancel: Bool = false) {
        lock.lock()
        let waiter = continuation, handle = progress
        if cancel { cancelled = true }
        continuation = nil
        progress = nil
        timer?.cancel()
        timer = nil
        lock.unlock()
        waiter?.resume(with: result)
        if cancel { handle?.cancel() }
    }
}

/// A single copy to a user-selected destination, independent of camera
/// membership, local editing receipts, and thumbnail scheduling.
final class DeviceCopy: ObservableObject {
    enum Source: Equatable {
        case camera(String)
        case disk(URL)
    }
    enum Key: Hashable {
        case capture(CameraReceipts.Capture)
        case file(URL)
    }
    struct Item {
        let key: Key
        let name: String
        let bytes: Int64
        let download: (URL, @escaping DeviceDownload.Completion) -> Progress?
    }
    struct Plan {
        var items: [Item] = []
        var issues: [String] = []
    }
    private(set) var source: Source?
    private(set) var destination: URL?
    private(set) var total = 0
    private(set) var copied = 0
    private(set) var processed = 0
    private(set) var issues: [String] = []
    private(set) var message = ""
    private(set) var retrying = false
    private var verified = Set<Key>()
    private var job: Task<Void, Never>?
    private var lastUpdate = Date.distantPast
    var running: Bool { job != nil }
    var percent: Int { total > 0 ? 100 * copied / total : 0 }
    var stateChanged: (() -> Void)?
    func contains(_ key: Key) -> Bool { verified.contains(key) }

    func uses(_ volume: URL) -> Bool {
        guard running else { return false }
        func inside(_ url: URL) -> Bool { url.path == volume.path || url.path.hasPrefix(volume.path + "/") }
        if let destination, inside(destination) { return true }
        if case .disk(let root) = source { return inside(root) }
        return false
    }

    func stop(_ reason: String = "Stopped") {
        guard let job else { return }
        message = reason
        job.cancel()
        objectWillChange.send()
    }

    // Never keep a full view of the camera grid invalidating at disk speed.
    private func refresh(force: Bool = false) {
        if force || Date().timeIntervalSince(lastUpdate) >= 0.12 {
            lastUpdate = Date()
            objectWillChange.send()
        }
    }

    static func scan(_ root: URL, destination: URL) throws -> Plan {
        let fm = FileManager.default
        let root = root.resolvingSymlinksInPath()
        let target = destination.resolvingSymlinksInPath()
        guard root.path != target.path, !target.path.hasPrefix(root.path + "/") else {
            throw NSError(domain: "DeviceCopy", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "Choose a destination outside the source device or folder."])
        }
        var plan = Plan()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        guard let files = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { url, error in
                plan.issues.append(url.lastPathComponent + " — " + error.localizedDescription)
                return !Task.isCancelled
            }) else { throw CocoaError(.fileReadUnknown) }
        for case let url as URL in files {
            try Task.checkCancellation()
            guard CameraImport.accepts(url.lastPathComponent) else { continue }
            do {
                let values = try url.resourceValues(forKeys: keys)
                guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                let file = url.standardizedFileURL, name = file.lastPathComponent
                let bytes = Int64(values.fileSize ?? 0), modified = values.contentModificationDate
                plan.items.append(Item(key: .file(file), name: name, bytes: bytes) { staging, complete in
                    do {
                        let current = try fm.attributesOfItem(atPath: file.path)
                        guard current[.type] as? FileAttributeType == .typeRegular,
                              current[.modificationDate] as? Date == modified else { throw CocoaError(.fileReadCorruptFile) }
                        try fm.copyItem(at: file, to: staging.appendingPathComponent(name))
                        complete(.success(name))
                    } catch { complete(.failure(error)) }
                    return nil
                })
            } catch { plan.issues.append(url.lastPathComponent + " — " + error.localizedDescription) }
        }
        return plan
    }

    // A missing external drive must never be recreated under /Volumes.
    private struct Destination: Equatable {
        let device: UInt64
        let inode: UInt64
        init(_ url: URL) throws {
            let info = try FileManager.default.attributesOfItem(atPath: url.path)
            guard info[.type] as? FileAttributeType == .typeDirectory,
                  let device = info[.systemNumber] as? NSNumber, let inode = info[.systemFileNumber] as? NSNumber
            else { throw CocoaError(.fileNoSuchFile) }
            self.device = device.uint64Value
            self.inode = inode.uint64Value
        }
    }

    @MainActor func start(source: Source, destination: URL, timeout: Duration = .seconds(60),
                          prepare: @escaping () throws -> Plan) {
        guard !running else { return }
        self.source = source
        self.destination = destination
        verified.removeAll()
        issues = []
        total = 0; copied = 0; processed = 0; retrying = false
        message = "Reading photos…"
        job = Task.detached(priority: .utility) { [self] in
            var failure: String?
            do {
                let identity = try Destination(destination)
                let plan = try prepare()
                try Task.checkCancellation()
                await MainActor.run {
                    total = plan.items.count
                    issues = plan.issues
                    message = ""
                    refresh(force: true)
                }
                var pending = plan.items
                for pass in 0...1 where !pending.isEmpty {
                    if pass == 1 { await MainActor.run { retrying = true; refresh(force: true) } }
                    var retry: [Item] = []
                    for item in pending {
                        try Task.checkCancellation()
                        guard try Destination(destination) == identity else { throw CocoaError(.fileNoSuchFile) }
                        do {
                            _ = try await CameraImport.copy(name: item.name, bytes: item.bytes, to: destination,
                                                            createDestination: false) { staging in
                                try await DeviceDownload.run(timeout: timeout) { complete in item.download(staging, complete) }
                            }
                            await MainActor.run {
                                verified.insert(item.key)
                                copied += 1
                                processed += 1
                                refresh()
                            }
                        } catch {
                            try Task.checkCancellation()
                            if pass == 0 { retry.append(item) }
                            else {
                                let detail = item.name + " — " + error.localizedDescription
                                await MainActor.run { issues.append(detail); processed += 1; refresh() }
                            }
                        }
                    }
                    pending = retry
                }
            } catch { failure = error.localizedDescription }
            let stopped = Task.isCancelled, error = failure
            await MainActor.run {
                if !stopped { message = error ?? (total == 0 ? "No photos found" : issues.isEmpty ? "Copied" : "Finished with errors") }
                job = nil
                retrying = false
                refresh(force: true)
                stateChanged?()
            }
        }
        refresh(force: true)
        stateChanged?()
    }
}
