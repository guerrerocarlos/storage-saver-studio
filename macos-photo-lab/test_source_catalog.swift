import Foundation

@main struct SourceCatalogTests {
    static func main() async throws {
        var zoom = FolderGridZoom()
        let normal = zoom.layout(available: 1200)
        precondition(normal.columns == 7)
        zoom.step(inward: true)
        let larger = zoom.layout(available: 1200)
        precondition(larger.width > normal.width && larger.columns < normal.columns)
        zoom.step(inward: false)
        precondition(zoom.scale == 1)
        let live = zoom.layout(available: 1200, pinch: 1.4)
        precondition(zoom.scale == 1 && live.width > normal.width)
        zoom.magnify(by: 1.4)
        precondition(zoom.layout(available: 1200) == live)
        zoom.magnify(by: 10)
        precondition(zoom.scale == 2.5 && zoom.layout(available: 100).columns == 1)
        zoom.magnify(by: 0.01)
        precondition(zoom.scale == 0.5 && zoom.layout(available: 1200).columns > normal.columns)
        print("Grid zoom steps, live pinch, committed scale and size limits verified")

        var order = CameraCopyOrder([0, 1, 3, 4, 7])
        precondition(order.next() == 0)
        order.prioritize(4)
        order.prioritize(7)
        precondition(order.next() == 7)
        order.prioritize(7)
        precondition(order.next() == 1)
        order.retry(1)
        precondition(order.next() == 1)
        precondition(order.next() == 3 && order.next() == 4)
        precondition(order.next() == nil && order.count == 0)

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root.appendingPathComponent("not-a-file.RAF"), withIntermediateDirectories: false)
        for name in ["A10.RAF", "A2.RAF", "A1.HEIC", "A11.JPG", ".preview.jpg", "video.MOV", "sidecar.json"] {
            try Data([1, 2]).write(to: root.appendingPathComponent(name))
        }
        let files = try PhotoFolder.contents(of: root)
        precondition(files.map(\.lastPathComponent) == ["A1.HEIC", "A2.RAF", "A10.RAF", "A11.JPG"])
        var folder = PhotoFolder(url: root)
        folder.toggle(files[1], in: files, anchor: nil)
        folder.toggle(files[3], in: files, anchor: files[1])
        folder.toggle(files[2], in: files, anchor: nil)
        precondition(folder.selected == [files[1], files[3]])
        let restored = try JSONDecoder().decode(PhotoFolder.self, from: JSONEncoder().encode(folder))
        precondition(restored == folder)

        var library = FilmstripSession<Int>()
        let ids = library.append(files, initialState: 0).ids
        library.selectOnly(ids[1])
        _ = library.select(ids[1], storing: 3, history: EditHistory())
        let visible = [ids[1], ids[3]]
        library.selectRange(to: ids[3], in: visible)
        precondition(library.selectedIDs == Set(visible))
        library.deactivate(storing: 19, history: EditHistory())
        precondition(library.selectedID == nil && library.selectedIDs.isEmpty)
        precondition(library.entry(id: ids[1])?.state == 19)
        library.selectAll(in: visible + [UUID()])
        precondition(library.exportItems(activeState: 8).map(\.entry.id) == visible)

        let ledger = root.appendingPathComponent("records.json")
        let capture = CameraReceipts.Capture(device: "A", folder: "100", name: "A1.HEIC", bytes: 2, date: Date())
        let second = CameraReceipts.Capture(device: "B", folder: "100", name: "A1.HEIC", bytes: 2, date: capture.date)
        try await CameraReceipts(manifest: ledger).record(capture, url: files[0])
        let reopened = CameraReceipts(manifest: ledger)
        let matches = await reopened.existing([capture, second])
        precondition(matches == [0: files[0]])
        try Data([3, 4]).write(to: files[0], options: .atomic)
        let replaced = await reopened.existing([capture])
        precondition(replaced.isEmpty)
        try fm.removeItem(at: files[0])
        let missing = await reopened.existing([capture])
        precondition(missing.isEmpty)
        print("Camera priority, retry, copy receipts, folder membership and scoped edit selection verified")
    }
}
