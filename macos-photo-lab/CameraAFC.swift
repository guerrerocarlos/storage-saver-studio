import Foundation
import ImageCaptureCore
import IOKit

/// Image Capture identifiers vary across OS versions. Only accept an exact
/// USB identity match, never the display name or the first phone in a list.
struct AFCIdentity {
    let identifiers: [String]
    let location: Int32

    private func usbSerial() -> String? {
        guard location != 0 else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,IOServiceMatching("IOUSBHostDevice"),&iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        while case let port = IOIteratorNext(iterator), port != 0 {
            defer { IOObjectRelease(port) }
            func property(_ key:String) -> Any? {
                IORegistryEntryCreateCFProperty(port,key as CFString,kCFAllocatorDefault,0)?.takeRetainedValue()
            }
            if (property("locationID") as? NSNumber)?.uint32Value == UInt32(bitPattern:location),
               (property("idVendor") as? NSNumber)?.intValue == 0x05ac {
                return property("USB Serial Number") as? String
            }
        }
        return nil
    }

    func match(_ devices:[String]) -> String? {
        func normalized(_ id:String) -> String { id.lowercased().replacingOccurrences(of:"-",with:"") }
        let ids = Set(identifiers.map(normalized).filter { !$0.isEmpty })
        let matches = devices.filter { ids.contains(normalized($0)) }
        if let serial = usbSerial() {
            let located = devices.filter { normalized($0) == normalized(serial) }
            guard located.count == 1, matches.isEmpty || matches == located else { return nil }
            return located[0]
        }
        return matches.count == 1 ? matches[0] : nil
    }
}

/// Image Capture owns the catalog, thumbnail requests and saved identities.
/// Only the bytes of a matching original are fetched through this interface.
protocol AFCFiles: AnyObject {
    func list(_ path: String) throws -> [String]
    func info(_ path: String) throws -> [String:String]
    func read(_ path: String, size: Int64, consume: (Data) throws -> Void) throws
}

private enum AFCError: Error { case unavailable, invalid, noMatch }

#if canImport(StudioAFC)
import StudioAFC

final class AFCReader: AFCFiles {
    private static let library: AFCFunctions? = {
        guard let path = Bundle.main.privateFrameworksURL?.appendingPathComponent("libimobiledevice-1.0.dylib").path else { return nil }
        return loadAFC(path)?.pointee
    }()
    private let api: AFCFunctions
    private let device: idevice_t
    private let client: afc_client_t

    init(matching selected: AFCIdentity) throws {
        guard let api = Self.library else { throw AFCError.unavailable }
        self.api = api
        var devices: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
        var count: Int32 = 0
        guard api.idevice_get_device_list(&devices, &count) == IDEVICE_E_SUCCESS, let devices else { throw AFCError.unavailable }
        defer { _ = api.idevice_device_list_free(devices) }
        let ids = (0..<Int(count)).compactMap { devices[$0].flatMap { String(validatingUTF8: $0) } }
        var phone: idevice_t?
        guard let id = selected.match(ids),
              api.idevice_new(&phone, id) == IDEVICE_E_SUCCESS, let phone else { throw AFCError.unavailable }
        var afc: afc_client_t?
        guard api.afc_client_start_service(phone, &afc, "Storage Saver Studio") == AFC_E_SUCCESS, let afc else {
            _ = api.idevice_free(phone)
            throw AFCError.unavailable
        }
        device = phone
        client = afc
    }

    deinit {
        // Dropping the last catalog can happen on the UI thread at unplug.
        DispatchQueue.global(qos:.utility).async { [api,client,device] in
            _ = api.afc_client_free(client)
            _ = api.idevice_free(device)
        }
    }

    private func strings(_ path: String, directory: Bool) throws -> [String] {
        var raw: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
        let status = directory ? api.afc_read_directory(client, path, &raw) : api.afc_get_file_info(client, path, &raw)
        if status == AFC_E_OBJECT_NOT_FOUND { return [] }
        guard status == AFC_E_SUCCESS, let raw else { throw AFCError.unavailable }
        defer { _ = api.afc_dictionary_free(raw) }
        var values = [String]()
        while let value = raw[values.count] {
            guard let text = String(validatingUTF8: value) else { throw AFCError.invalid }
            values.append(text)
        }
        return values
    }

    func list(_ path: String) throws -> [String] {
        try strings(path, directory: true).filter { !$0.hasPrefix(".") && !$0.isEmpty && !$0.contains("/") }
    }

    func info(_ path: String) throws -> [String:String] {
        let fields = try strings(path, directory: false)
        guard fields.count.isMultiple(of: 2) else { throw AFCError.invalid }
        var result = [String:String]()
        for i in stride(from: 0, to: fields.count, by: 2) { result[fields[i]] = fields[i+1] }
        return result
    }

    func read(_ path: String, size: Int64, consume: (Data) throws -> Void) throws {
        var handle: UInt64 = 0
        guard api.afc_file_open(client, path, AFC_FOPEN_RDONLY, &handle) == AFC_E_SUCCESS else { throw AFCError.unavailable }
        defer { _ = api.afc_file_close(client, handle) }
        var remaining = size
        while remaining > 0 {
            let length = Int(min(remaining, 1_048_576))
            var data = Data(count: length)
            var count: UInt32 = 0
            let status = data.withUnsafeMutableBytes { buffer in
                api.afc_file_read(client, handle, buffer.baseAddress!.assumingMemoryBound(to: CChar.self), UInt32(length), &count)
            }
            guard status == AFC_E_SUCCESS, count > 0, count <= length else { throw AFCError.invalid }
            data.count = Int(count)
            try consume(data)
            remaining -= Int64(count)
        }
    }
}
#endif

/// One serialized reader per active USB camera. No device I/O during grid
/// enumeration. Only index folder names when iOS supplies virtual PTP paths.
/// The serial queue owns the connection and indexes. The lock protects
/// invalidation and fallback while cancellation can race the driver.
final class CameraAFC: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Studio.AFC", qos: .utility)
    private let connect: () throws -> AFCFiles
    private lazy var files = try? connect()
    private var indexes = [String: [String: [String]]]()
    private let lock = NSLock()
    private var disabled = false
    private var closed = false
    private let timeout: Duration
    private let report: (Bool) -> Void

    init(timeout: Duration = .seconds(5), report: @escaping (Bool) -> Void = { _ in },
         connect: @escaping () throws -> AFCFiles) {
        self.timeout = timeout
        self.report = report
        self.connect = connect
    }

    static func session(for camera: ICCameraDevice, report: @escaping (Bool) -> Void) -> CameraAFC? {
        #if canImport(StudioAFC)
        let name = camera.name?.lowercased() ?? ""
        guard camera.usbVendorID == 0x05ac || camera.isAccessRestrictedAppleDevice ||
              name.contains("iphone") || name.contains("ipad") else { return nil }
        let identifiers = [camera.serialNumberString, camera.uuidString, camera.persistentIDString].compactMap { $0 }
        let identity = AFCIdentity(identifiers: identifiers, location: camera.usbLocationID)
        return CameraAFC(report: report) { try AFCReader(matching: identity) }
        #else
        return nil
        #endif
    }

    func invalidate() {
        lock.withLock { closed = true }
    }

    private func disable() {
        lock.withLock { disabled = true }
    }

    private func check(_ progress: Progress) throws {
        if progress.isCancelled || lock.withLock({ closed || disabled }) { throw CancellationError() }
    }

    private func lookup(_ key: String, root: String, files: AFCFiles, progress: Progress) throws -> [String] {
        if indexes[root] == nil {
            var index = [String: [String]]()
            for folder in try files.list(root) {
                try check(progress)
                let path = root + "/" + folder
                guard try files.info(path)["st_ifmt"] == "S_IFDIR" else { continue }
                for entry in try files.list(path) {
                    index[entry.lowercased(), default: []].append(path + "/" + entry)
                }
                progress.completedUnitCount += 1
            }
            indexes[root] = index
        }
        return indexes[root]?[key.lowercased()] ?? []
    }

    private func resolve(_ name: String, parent: String, size: Int64, files: AFCFiles,
                         progress: Progress) throws -> (String, [String:String]) {
        guard CameraImport.accepts(name), size > 0 else { throw AFCError.invalid }
        func candidate(_ path: String) throws -> (String, [String:String])? {
            try check(progress)
            let info = try files.info(path)
            guard info["st_ifmt"] == "S_IFREG", Int64(info["st_size"] ?? "") == size,
                  info["st_mtime"] != nil else { return nil }
            return (path, info)
        }
        let folder = !parent.isEmpty && !parent.hasPrefix(".") && !parent.contains("/") && !parent.contains("\0")
        let direct = folder ? "/DCIM/" + parent + "/" + name : "/DCIM/" + name
        if let exact = try candidate(direct) { return exact }

        // Do not substitute a namesake from another real camera folder.
        let physical = try folder && files.info("/DCIM/" + parent)["st_ifmt"] == "S_IFDIR"
        var paths = physical ? [] : try lookup(name, root: "/DCIM", files: files, progress: progress)
        // iOS can expose an edit as IMG_E1234.JPG while keeping the bytes
        // under the original IMG_1234 mutation directory.
        if name.uppercased().hasPrefix("IMG_E") {
            let stem = "IMG_" + (name as NSString).deletingPathExtension.dropFirst(5)
            let ext = (name as NSString).pathExtension.lowercased()
            let edits = try lookup(stem, root: "/PhotoData/Mutations/DCIM", files: files, progress: progress)
            let extensions = ["jpg", "jpeg"].contains(ext) ? ["jpg", "jpeg"] : [ext]
            for edit in edits {
                try check(progress)
                if physical && (edit as NSString).deletingLastPathComponent != "/PhotoData/Mutations/DCIM/" + parent { continue }
                let dir = edit + "/Adjustments"
                for file in try files.list(dir) where extensions.contains((file as NSString).pathExtension.lowercased())
                    && (file as NSString).deletingPathExtension.lowercased() == "fullsizerender" {
                    paths.append(dir + "/" + file)
                }
            }
        }
        let matches = try paths.compactMap(candidate)
        guard matches.count == 1 else { throw AFCError.noMatch }
        return matches[0]
    }

    private func copy(_ name: String, parent: String, size: Int64, to partial: URL, progress: Progress) throws {
        try check(progress)
        guard let files else { disable(); throw AFCError.unavailable }
        let (path, before) = try resolve(name, parent: parent, size: size, files: files, progress: progress)
        try check(progress)
        try Data().write(to: partial, options: .withoutOverwriting)
        let output = try FileHandle(forWritingTo: partial)
        defer { try? output.close() }
        var written: Int64 = 0
        try files.read(path, size: size) { data in
            try check(progress)
            guard !data.isEmpty, data.count <= size - written else { throw AFCError.invalid }
            try output.write(contentsOf: data)
            written += Int64(data.count)
            progress.completedUnitCount += Int64(data.count)
        }
        try check(progress)
        let after = try files.info(path)
        guard written == size, ["st_size","st_ifmt","st_mtime","st_birthtime"].allSatisfy({ before[$0] == after[$0] })
        else { throw AFCError.invalid }
        try output.close()
    }

    func download(_ name: String, parent: String, size: Int64, to staging: URL,
                  fallback: @escaping DeviceDownload.Start, complete: @escaping DeviceDownload.Completion) -> Progress? {
        let state = lock.withLock { (closed, disabled) }
        if state.0 { complete(.failure(CancellationError())); return nil }
        if state.1 { return fallback(complete) }
        let handle = Progress(totalUnitCount: size)
        let task = Task.detached(priority: .utility) { [self] in
            let partial = staging.appendingPathComponent(".afc-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: partial) }
            do {
                // Never let a timed-out AFC call and Image Capture write the same path.
                _ = try await DeviceDownload.run(timeout: timeout, inactivity: true) { finish in
                    let progress = Progress(totalUnitCount: size)
                    self.queue.async {
                        do {
                            try self.copy(name, parent: parent, size: size, to: partial, progress: progress)
                            finish(.success(name))
                        } catch { finish(.failure(error)) }
                    }
                    return progress
                }
                try Task.checkCancellation()
                guard !lock.withLock({ closed }) else { throw CancellationError() }
                try FileManager.default.moveItem(at: partial, to: staging.appendingPathComponent(name))
                report(true)
                complete(.success(name))
            } catch {
                if (error as? URLError)?.code == .timedOut { disable() }
                do {
                    try Task.checkCancellation()
                    guard !lock.withLock({ closed }) else { throw CancellationError() }
                    let saved = try await DeviceDownload.run(timeout: .seconds(60), start: fallback)
                    report(false)
                    complete(.success(saved))
                } catch { complete(.failure(error)) }
            }
        }
        handle.cancellationHandler = { task.cancel() }
        return handle
    }
}
