import AppKit

@main struct CameraImportTests {
    static func main() async throws {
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
        try await selectedImports(folder)
        print("Camera import tests passed")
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
        // Warm more than the 128-entry grid budget while the first pending
        // thumbnail is still visible in the carousel.
        for n in 0..<140 { try data.write(to: folder.appendingPathComponent("extra-\(n).jpg")) }
        restored.openFolder(folder)
        try await wait { !restored.scanning && restored.slots.count == 143 }
        let visibleID = restored.slots[0].id
        restored.requestThumbnails([visibleID])
        try await wait { restored.thumbnail(visibleID) != nil }
        let visibleImage = restored.thumbnail(visibleID)
        try await wait { !restored.cachingPreviews }
        precondition(restored.thumbnail(visibleID) === visibleImage && restored.slots[0].local == nil)
        precondition(restored.slots.contains { $0.local == firstURL } && !restored.pending)
        restored.flush()
        print("Device removal, scoped cache cleanup, carousel reuse and retained originals verified")
        print("Preview caching, selective copying, cancellation, offline prompts and reconnect verified")
    }
}
