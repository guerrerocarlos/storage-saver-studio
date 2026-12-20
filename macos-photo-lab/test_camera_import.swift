import AppKit

@main struct CameraImportTests {
    static func main() async throws {
        let reading = CameraScanStage.reading
        precondition(reading.title(percent: 42).contains("42%"))
        for percent in [0, 100, 101] {
            precondition(!reading.title(percent: percent).contains("%"))
        }
        precondition(CameraScanStage.preparing.title(percent: 42) != reading.title(percent: 42))
        precondition(CameraScanStage.locked.title(percent: 42).contains("Unlock"))
        for name in ["A.RAF", "B.JPG", "C.heic", "DSC 0001.NEF"] {
            precondition(CameraImport.accepts(name))
        }
        for name in ["", ".", "x.MOV", "x.AVI", "x.sss.json", ".hidden.jpg", "../x.RAF",
                     "/x.RAF", "a/b.JPG", "a\\b.JPG", "a:b.JPG", "x\0.JPG"] {
            precondition(!CameraImport.accepts(name))
        }

        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: folder) }
        let name = "DSCF0001.RAF"
        func copy(_ data: Data) async throws -> URL {
            try await CameraImport.copy(name: name, bytes: Int64(data.count), to: folder) { staging in
                try data.write(to: staging.appendingPathComponent(name))
                return name
            }
        }
        let original = try await copy(Data([0, 1]))
        let repeatCopy = try await copy(Data([0, 1]))
        let collision = try await copy(Data([0, 2]))
        let repeatCollision = try await copy(Data([0, 2]))
        precondition(original.lastPathComponent == name && repeatCopy == original)
        precondition(collision.lastPathComponent == "DSCF0001-2.RAF" && repeatCollision == collision)
        let saved = try Data(contentsOf: original)
        precondition(saved == Data([0, 1]))

        for problem in ["short", "failure", "wrong name", "symlink"] {
            do {
                _ = try await CameraImport.copy(name: name, bytes: 2, to: folder) { staging in
                    let file = staging.appendingPathComponent(name)
                    if problem == "symlink" {
                        try fm.createSymbolicLink(at: file, withDestinationURL: original)
                    } else {
                        try Data([3]).write(to: file)
                    }
                    if problem == "failure" { throw CocoaError(.fileReadUnknown) }
                    return problem == "wrong name" ? "../" + name : name
                }
                preconditionFailure("Published a failed transfer: " + problem)
            } catch {}
        }
        let remaining = try fm.contentsOfDirectory(atPath: folder.path)
        precondition(Set(remaining) == [name, "DSCF0001-2.RAF"])
        try await verifyAFC(in: folder.appendingPathComponent("AFC"))
        try await deviceCopies(folder)
        try await selectedImports(folder)
        print("Camera import tests passed")
    }

    @MainActor static func deviceCopies(_ root: URL) async throws {
        let fm = FileManager.default
        let drive = root.appendingPathComponent("device", isDirectory: true)
        let nested = drive.appendingPathComponent("DCIM/100CAM", isDirectory: true)
        let output = root.appendingPathComponent("backup", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        let a = drive.appendingPathComponent("frame.JPG"), b = nested.appendingPathComponent("frame.JPG")
        try Data([1, 2]).write(to: a)
        try Data([3, 4]).write(to: b)
        try Data([1]).write(to: nested.appendingPathComponent("movie.mov"))
        try fm.createSymbolicLink(at: nested.appendingPathComponent("link.jpg"), withDestinationURL: a)
        try Data([9, 9]).write(to: output.appendingPathComponent("frame.JPG"))
        let sync = CameraSync(root: root.appendingPathComponent("copy-session"))
        let copy = sync.deviceCopy
        func wait(_ ready: () -> Bool, line: UInt = #line) async throws {
            for _ in 0..<500 {
                if ready() { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            preconditionFailure("Copy timed out at line \(line)")
        }
        for _ in 0..<2 {
            sync.copyAll(.disk(drive), to: output)
            precondition(copy.running && copy.uses(drive) && copy.uses(output))
            try await wait { !copy.running }
            precondition(copy.total == 2 && copy.copied == 2 && copy.percent == 100 && copy.issues.isEmpty, "\(copy.issues)")
            precondition(copy.contains(.file(a)) && copy.contains(.file(b)) && sync.imported.isEmpty)
            let names = try fm.contentsOfDirectory(atPath: output.path)
            precondition(Set(names) == ["frame.JPG", "frame-2.JPG", "frame-3.JPG"])
            let data = try names.map { try Data(contentsOf: output.appendingPathComponent($0)) }
            precondition(Set(data) == [Data([9,9]), Data([1,2]), Data([3,4])])
        }
        sync.copyAll(.disk(drive), to: nested)
        try await wait { !copy.running }
        precondition(copy.total == 0 && copy.message.contains("outside"))
        let calls = NSLock()
        var log = [String]()
        var late: DeviceDownload.Completion?
        let handle = Progress(totalUnitCount: 1)
        let names = ["timeout", "short", "broken", "retry", "healthy"]
        let items = names.map { stem -> DeviceCopy.Item in
            let name = stem + ".RAF"
            return .init(key: .file(drive.appendingPathComponent(name)), name: name, bytes: 2) { staging, finish in
                let first = calls.withLock { () -> Bool in
                    let first = !log.contains(stem)
                    log.append(stem)
                    return first
                }
                if stem == "timeout" {
                    calls.withLock { late = finish }
                    return handle
                }
                if stem == "broken" || (stem == "retry" && first) {
                    finish(.failure(CocoaError(.fileReadUnknown)))
                    return nil
                }
                do {
                    try Data(stem == "short" ? [1] : [7, 8]).write(to: staging.appendingPathComponent(name))
                    finish(.success(name))
                    finish(.failure(CocoaError(.fileReadUnknown))) // duplicate late callback
                } catch { finish(.failure(error)) }
                return nil
            }
        }
        copy.start(source: .camera("test"), destination: output, timeout: .milliseconds(100)) { .init(items: items) }
        try await wait { !copy.running }
        calls.withLock { late?(.success("timeout.RAF")) }
        precondition(handle.isCancelled && log == names + Array(names.dropLast()))
        precondition(copy.total == 5 && copy.copied == 2 && copy.processed == 5 && copy.percent == 40)
        precondition(copy.issues.count == 3 && !copy.contains(items[0].key) && copy.contains(items[3].key) && copy.contains(items[4].key))
        let files = try fm.contentsOfDirectory(atPath: output.path)
        precondition(!files.contains(where: { $0.hasPrefix(".sss-import") || $0 == "short.RAF" || $0 == "timeout.RAF" }))
        precondition(files.contains("healthy.RAF") && files.contains("retry.RAF"))
        copy.start(source: .camera("test"), destination: output) { .init(items: items) }
        try await wait { calls.withLock { log.count > 9 } }
        copy.stop()
        try await wait { !copy.running }
        precondition(copy.copied == 0 && copy.message == "Stopped")
        let unavailable = root.appendingPathComponent("unmounted", isDirectory: true)
        sync.copyAll(.disk(drive), to: unavailable)
        try await wait { !copy.running }
        precondition(copy.copied == 0 && !fm.fileExists(atPath: unavailable.path))
        print("Device copy verified recursive discovery, collisions, repeated runs, partials, late callbacks, timeouts, retry, progress and Stop")
    }

    @MainActor static func selectedImports(_ root: URL) async throws {
        func wait(_ ready: () -> Bool, line: UInt = #line) async throws {
            for _ in 0..<500 {
                if ready() { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            preconditionFailure("Import timed out at line \(line)")
        }
        let folder = root.appendingPathComponent("card", isDirectory: true)
        let destination = root.appendingPathComponent("local", isDirectory: true)
        let support = root.appendingPathComponent("app", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 32,
                                  bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let data = rep.representation(using: .jpeg, properties: [:])!
        for name in ["one.jpg", "two.jpg", "three.jpg"] {
            try data.write(to: folder.appendingPathComponent(name))
        }
        let sync = CameraSync(root: support, destination: destination)
        await sync.restore()
        sync.openFolder(folder)
        try await wait { !sync.scanning && sync.slots.count == 3 }
        let ids = sync.slots.map(\.id)
        try await wait { ids.allSatisfy { sync.thumbnail($0) != nil } }
        precondition(!sync.pending && !fm.fileExists(atPath: destination.path))
        sync.pause()
        sync.extendSelection(1)
        sync.extendSelection(1)
        precondition(sync.selected == Set(ids.prefix(2)) && sync.keyboardTarget == ids[1])
        sync.extendSelection(-1)
        precondition(sync.selected == [ids[0]])
        sync.selectAll(false)
        precondition(sync.include([ids[1], ids[0]]))
        precondition(sync.selected == Set(ids.prefix(2)))
        precondition(sync.include([ids[0]]))
        precondition(sync.selected == Set(ids.prefix(2)))
        sync.toggle(ids[1], range: false)
        sync.resume()
        try await wait { !sync.pending && sync.slots[0].local != nil }
        let files = try fm.contentsOfDirectory(atPath: destination.path)
        precondition(files == ["one.jpg"] && sync.selected == [ids[0]])
        let firstURL = sync.slots[0].local!
        precondition(sync.thumbnail(for: firstURL) === sync.thumbnail(ids[0]))
        sync.toggle(ids[0], range: false)
        precondition(sync.selected.isEmpty && sync.slots[0].local != nil)
        sync.flush()
        try fm.moveItem(at: folder, to: root.appendingPathComponent("unmounted"))
        let reopened = CameraSync(root: support, destination: destination)
        await reopened.restore()
        precondition(reopened.previewID(for: firstURL) == ids[0] && reopened.activeID == nil)
        var published: UUID?
        reopened.thumbnailChanged = { published = $0 }
        reopened.requestThumbnails([ids[0]])
        try await wait { published == ids[0] && reopened.thumbnail(for: firstURL) != nil }
        var prompt: String?
        reopened.reconnect = { prompt = $0 }
        reopened.openFolder(folder)
        try await wait { !reopened.scanning }
        precondition(reopened.available.isEmpty && reopened.slots.map(\.id) == ids)
        reopened.requestGridThumbnails(ids)
        try await wait { ids.allSatisfy { reopened.thumbnail($0) != nil } }
        precondition(!reopened.include([ids[1]]))
        precondition(prompt == "card" && reopened.selected.isEmpty && !reopened.pending)
        reopened.toggle(ids[0], range: false)
        precondition(reopened.selected == [ids[0]] && !reopened.pending)
        prompt = nil
        reopened.extendSelection(1)
        precondition(prompt == "card" && reopened.selected == [ids[0]] && !reopened.pending)
        try fm.moveItem(at: root.appendingPathComponent("unmounted"), to: folder)
        reopened.openFolder(folder)
        try await wait { !reopened.scanning }
        precondition(reopened.available == Set(ids) && reopened.selected == [ids[0]])
        reopened.toggle(ids[1], range: false)
        try await wait { !reopened.pending && reopened.slots[1].local != nil }
        let after = try fm.contentsOfDirectory(atPath: destination.path)
        precondition(Set(after) == ["one.jpg", "three.jpg"])
        try await wait { !reopened.cachingPreviews }
        // Give another camera its own preview and a real receipt. No hardware
        // or previews from the user's library participate in this test.
        let capture = CameraSync.Capture(device: "camera", folder: "DCIM", name: "test.jpg",
                                         bytes: Int64(data.count), date: nil)
        let other = destination.appendingPathComponent("test.jpg")
        try data.write(to: other)
        await reopened.record(capture, url: other, name: "Test camera")
        let otherID = reopened.previewID(for: other)!
        let disk = DevicePreviews(root: support.appendingPathComponent("Device Previews"))
        let oversized = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
        let scaled = try await disk.store(otherID, image: oversized)
        precondition(scaled?.size == NSSize(width: 384, height: 216))
        _ = try await disk.store(otherID, data: data, file: nil)
        reopened.requestThumbnails([otherID])
        try await wait { reopened.thumbnail(for: other) != nil }
        await reopened.removeDevices(["camera"])
        precondition(reopened.activeID == DeviceCatalog.key(for: folder))
        precondition(reopened.thumbnail(otherID) == nil && reopened.previewID(for: other) == nil)
        let deleted = await disk.read(otherID)
        let kept = await disk.read(ids[0])
        precondition(deleted == nil && kept != nil && reopened.thumbnail(ids[0]) != nil)
        await reopened.record(capture, url: other, slotID: otherID)
        precondition(reopened.catalogs["camera"] == nil)
        reopened.pause()
        precondition(reopened.include([ids[2]]) && reopened.pending)
        await reopened.removeVolume(folder)
        precondition(reopened.activeID == nil && !reopened.pending && reopened.catalogs.isEmpty)
        for id in ids {
            let image = await disk.read(id)
            precondition(image == nil && reopened.thumbnail(id) == nil)
        }
        reopened.flush()
        let restored = CameraSync(root: support, destination: destination)
        await restored.restore()
        precondition(restored.catalogs.isEmpty && restored.previewID(for: firstURL) == nil)
        let receipts = CameraReceipts(manifest: support.appendingPathComponent("Camera Copies.json"))
        let verified = await receipts.existing([capture])
        let original = try Data(contentsOf: firstURL)
        precondition(verified[0] == other && original == data && fm.fileExists(atPath: folder.path))
        // Simulate a large device without private photos or a USB camera.
        for n in 0..<4093 { try data.write(to: folder.appendingPathComponent("extra-\(n).jpg")) }
        let started = ContinuousClock.now
        restored.openFolder(folder)
        try await wait { !restored.scanning && restored.slots.count == 4096 }
        let scanTime = started.duration(to: .now)
        let previewRoot = support.appendingPathComponent("Device Previews")
        func cached() throws -> Set<String> { Set(try fm.contentsOfDirectory(atPath: previewRoot.path)) }
        let initial = try cached()
        precondition(initial.isEmpty && !restored.cachingPreviews && !restored.pending)
        let visibleID = restored.slots[0].id
        restored.requestThumbnails([visibleID])
        try await wait { restored.thumbnail(visibleID) != nil }
        let visibleImage = restored.thumbnail(visibleID)
        for start in stride(from: 30, to: 4000, by: 30) {
            restored.requestGridThumbnails(restored.slots[start..<(start+24)].map(\.id))
        }
        let lastScreen = restored.slots.suffix(24).map(\.id)
        restored.requestGridThumbnails(lastScreen)
        try await wait { lastScreen.allSatisfy { restored.thumbnail($0) != nil } }
        let written = try cached()
        precondition(written == Set(([visibleID] + lastScreen).map { $0.uuidString + ".jpg" }))
        print("4,096 photos scanned in \(scanTime). Only \(written.count) previews written for 24 visible tiles and one carousel item")
        restored.requestGridThumbnails(restored.slots[100..<120].map(\.id))
        restored.requestGridThumbnails([])
        try await Task.sleep(for: .milliseconds(120))
        let afterLeaving = try cached()
        precondition(afterLeaving == written)
        restored.pause()
        precondition(restored.include([visibleID, restored.slots[3000].id]))
        precondition(restored.selectedSlots.map(\.id) == [visibleID, restored.slots[3000].id])
        restored.selectAll(false)
        let afterScrolling = try fm.contentsOfDirectory(atPath: destination.path)
        precondition(Set(afterScrolling) == Set(after + ["test.jpg"]))
        precondition(restored.thumbnail(visibleID) === visibleImage && restored.slots[0].local == nil)
        precondition(restored.slots.contains { $0.local == firstURL } && !restored.pending)
        restored.flush()
        // No device preview was available for this visible photo. Completing
        // the copy should fill the placeholder without another scroll event.
        let offline = CameraSync(root: support, destination: destination)
        await offline.restore()
        offline.openOffline(DeviceCatalog.key(for: folder))
        let unseen = offline.slots[2000]
        offline.requestThumbnails([unseen.id, visibleID])
        try await wait { offline.thumbnail(visibleID) != nil }
        precondition(offline.thumbnail(unseen.id) == nil)
        let local = destination.appendingPathComponent(unseen.capture.name)
        try data.write(to: local)
        await offline.record(unseen.capture, url: local, slotID: unseen.id)
        try await wait { offline.thumbnail(unseen.id) != nil }
        offline.flush()
        print("A visible photo with no device thumbnail recovered from its local copy")
        print("Device removal, scoped cache cleanup, carousel reuse and retained originals verified")
        print("Preview caching, selective copying, cancellation, offline prompts and reconnect verified")
    }
}

extension CameraImportTests {
    private final class Phone: AFCFiles {
        var content: [String: Data] = [:]
        var partial = false, changed = false
        var delay: TimeInterval = 0
        var reads = 0
        var lists = [String: Int]()

        func list(_ path: String) throws -> [String] {
            lists[path, default: 0] += 1
            let prefix = path + "/"
            return Array(Set(content.keys.filter { $0.hasPrefix(prefix) }.compactMap {
                $0.dropFirst(prefix.count).split(separator: "/").first.map(String.init)
            }))
        }

        func info(_ path: String) throws -> [String:String] {
            if let file = content[path] {
                return ["st_ifmt":"S_IFREG", "st_size":String(file.count), "st_mtime":changed ? String(reads) : "1"]
            }
            return content.keys.contains { $0.hasPrefix(path + "/") } ? ["st_ifmt":"S_IFDIR"] : [:]
        }

        func read(_ path: String, size: Int64, consume: (Data) throws -> Void) throws {
            let data = content[path]!
            reads += 1
            try consume(data.prefix(1))
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            if !partial { try consume(data.dropFirst()) }
        }
    }

    static func verifyAFC(in folder: URL) async throws {
        let identity = AFCIdentity(identifiers: ["00008030-ab12"], location: 0)
        precondition(identity.match(["other", "00008030AB12"]) == "00008030AB12")
        precondition(identity.match(["other"]) == nil)
        precondition(identity.match(["00008030AB12", "00008030-ab12"]) == nil)
        precondition(AFCIdentity(identifiers: [], location: 0).match(["other"]) == nil)
        let original = Data([7,8,9]), ptp = Data([1,2,3])
        let phone = Phone()
        phone.content = [
            "/DCIM/100APPLE/IMG_0001.HEIC": original,
            "/DCIM/100APPLE/IMG_0002.JPG": original,
            "/DCIM/101APPLE/IMG_0002.JPG": Data([4,5,6]),
            "/PhotoData/Mutations/DCIM/100APPLE/IMG_0001/Adjustments/FullSizeRender.jpeg": original
        ]
        let session = CameraAFC { phone }
        func verify(_ reader: CameraAFC, _ name: String, _ parent: String, direct: Bool) async throws {
            let url = try await CameraImport.copy(name: name, bytes: 3, to: folder) { staging in
                try await DeviceDownload.run(timeout: .seconds(2)) { finish in
                    reader.download(name, parent: parent, size: 3, to: staging, fallback: { done in
                        precondition(!direct, "Unexpected PTP download")
                        let output = staging.appendingPathComponent(name)
                        precondition(!FileManager.default.fileExists(atPath: output.path))
                        do { try ptp.write(to: output); done(.success(name)) }
                        catch { done(.failure(error)) }
                        return nil
                    }, complete: finish)
                }
            }
            let result = try Data(contentsOf: url)
            precondition(result == (direct ? original : ptp))
        }
        try await verify(session, "IMG_0001.HEIC", "100APPLE", direct: true)
        precondition(phone.lists.isEmpty)
        try await verify(session, "IMG_0001.HEIC", "202612__", direct: true)
        try await verify(session, "IMG_E0001.JPG", "202612__", direct: true)
        try await verify(session, "IMG_0002.JPG", "202612__", direct: false)
        try await verify(session, "IMG_0001.HEIC", "101APPLE", direct: false)
        precondition(phone.lists["/DCIM"] == 1 && phone.reads == 3)
        phone.changed = true
        try await verify(session, "IMG_0001.HEIC", "100APPLE", direct: false)
        phone.changed = false
        phone.partial = true
        try await verify(session, "IMG_0001.HEIC", "100APPLE", direct: false)
        let unavailable = CameraAFC { throw CocoaError(.fileReadNoPermission) }
        try await verify(unavailable, "IMG_0001.HEIC", "100APPLE", direct: false)
        phone.partial = false
        phone.delay = 0.35
        let slow = CameraAFC(timeout: .milliseconds(50)) { phone }
        try await verify(slow, "IMG_0001.HEIC", "100APPLE", direct: false)
        try await Task.sleep(for: .milliseconds(420))
        let interrupted = CameraAFC { phone }
        let cancel = Task {
            try await CameraImport.copy(name: "IMG_0001.HEIC", bytes: 3, to: folder) { staging in
                try await DeviceDownload.run(timeout: .seconds(2)) { finish in
                    interrupted.download("IMG_0001.HEIC", parent: "100APPLE", size: 3, to: staging,
                                         fallback: { _ in fatalError("Stop must not request PTP") }, complete: finish)
                }
            }
        }
        try await Task.sleep(for: .milliseconds(70))
        cancel.cancel()
        do { _ = try await cancel.value; fatalError("Cancelled AFC copy published") }
        catch is CancellationError {}
        try await Task.sleep(for: .milliseconds(420))
        let saved = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        precondition(!saved.contains(where: { $0.hasPrefix(".") }))
        print("AFC device matching, originals, virtual folders, edits, collisions, changes, short reads, timeout fallback and cancellation verified")
    }
}
