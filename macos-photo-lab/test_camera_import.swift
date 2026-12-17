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
        precondition(sync.include([ids[1], ids[0]]))
        precondition(sync.selected == Set(ids.prefix(2)))
        precondition(sync.include([ids[0]]))
        precondition(sync.selected == Set(ids.prefix(2)))
        sync.toggle(ids[1], range: false)
        sync.resume()
        try await wait { !sync.pending && sync.slots[0].local != nil }
        let files = try fm.contentsOfDirectory(atPath: destination.path)
        precondition(files == ["one.jpg"] && sync.selected == [ids[0]])
        sync.toggle(ids[0], range: false)
        precondition(sync.selected.isEmpty && sync.slots[0].local != nil)
        sync.flush()
        try fm.moveItem(at: folder, to: root.appendingPathComponent("unmounted"))
        let reopened = CameraSync(root: support, destination: destination)
        await reopened.restore()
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
        try fm.moveItem(at: root.appendingPathComponent("unmounted"), to: folder)
        reopened.openFolder(folder)
        try await wait { !reopened.scanning }
        precondition(reopened.available == Set(ids) && reopened.selected == [ids[0]])
        reopened.toggle(ids[1], range: false)
        try await wait { !reopened.pending && reopened.slots[1].local != nil }
        let after = try fm.contentsOfDirectory(atPath: destination.path)
        precondition(Set(after) == ["one.jpg", "three.jpg"])
        reopened.flush()
        print("Preview caching, selective copying, cancellation, offline prompts and reconnect verified")
    }
}
