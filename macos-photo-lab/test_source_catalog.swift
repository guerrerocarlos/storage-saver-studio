import Foundation

@main struct SourceCatalogTests {
    static func main() async throws {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        let orderIDs = [a,b,c,d]
        var range = GridSelectionRange<UUID>()
        precondition(range.step(-1, in: orderIDs, selected: []) == [d])
        precondition(range.step(1, in: orderIDs, selected: [d]) == nil)
        precondition(range.step(-1, in: orderIDs, selected: [d]) == [c,d])
        precondition(range.step(1, in: orderIDs, selected: [c,d]) == [d])
        range = .init(b, through: c, preserving: [a])
        precondition(range.step(1, in: orderIDs, selected: [a,b,c]) == Set(orderIDs))
        precondition(range.step(-1, in: orderIDs, selected: Set(orderIDs)) == [a,b,c])
        precondition(range.step(-1, in: orderIDs, selected: [a,b,c]) == [a,b])
        precondition(range.keyboardTarget == b)
        range = .init()
        precondition(range.step(1, in: orderIDs, selected: [a,c]) == [a,c,d])
        precondition(range.step(1, in: [], selected: []) == nil)
        var thumbnails = CameraThumbnailRequests()
        thumbnails.setGrid([a, b, c])
        thumbnails.setCarousel([b, d])
        precondition(thumbnails.next() == b && thumbnails.next() == d)
        thumbnails.setCarousel([b, d])
        precondition(thumbnails.next() == a && thumbnails.next() == c && thumbnails.isEmpty)
        thumbnails.setGrid([c])
        thumbnails.setCarousel([a])
        precondition(thumbnails.next() == a && thumbnails.next() == c && thumbnails.isEmpty)
        thumbnails.setGrid([a, b, c])
        thumbnails.setGrid([])
        precondition(thumbnails.next() == a && thumbnails.isEmpty)
        print("Shared carousel and grid thumbnail requests verified")

        var drag = PhotoGridDrag(start: 7)
        precondition(drag.range == 7...7)
        drag.move(to: 14)
        precondition(drag.range == 7...14)
        drag.move(to: 10)
        precondition(drag.range == 7...10)
        drag.move(to: 2)
        precondition(drag.range == 2...7)
        precondition(Set([0, 4, 19]).union(drag.range) == [0, 2, 3, 4, 5, 6, 7, 19])
        print("Inclusive forward, shortened, reversed and additive grid ranges verified")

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

        let history = GridScrollHistory()
        let photos = (0..<100).map { _ in UUID() }
        let camera = GridScrollHistory.Source.device("test")
        let directory = GridScrollHistory.Source.folder(URL(fileURLWithPath: "/example"))
        typealias Viewport = GridScrollHistory.Viewport
        // 20 rows at 100 points each, plus outer padding minus final spacing.
        let scrolled = Viewport(offset: 725, contentHeight: 2016, height: 500, count: 100, columns: 5, tileWidth: 120)!
        history.remember(camera, in: scrolled, items: photos, id: \.self)
        precondition(Viewport(offset: 0, contentHeight: 28, height: 500, count: 0, columns: 5, tileWidth: 120) == nil)
        precondition(history.restoredOffset(.all, in: scrolled, items: photos, id: \.self) == nil)
        precondition(history.restoredOffset(directory, in: scrolled, items: photos, id: \.self) == nil)
        precondition(history.restoredOffset(camera, in: scrolled, items: photos, id: \.self) == 725)
        let revised = Viewport(offset: 0, contentHeight: 2028, height: 500, count: 100, columns: 5, tileWidth: 120)!
        precondition(history.restoredOffset(camera, in: revised, items: photos, id: \.self) == 725)
        let zoomedGrid = Viewport(offset: 0, contentHeight: 3016, height: 500, count: 100, columns: 4, tileWidth: 150)!
        precondition(history.restoredOffset(camera, in: zoomedGrid, items: photos, id: \.self) == 990)
        let shifted = Array(photos.suffix(5) + photos.dropLast(5))
        precondition(history.restoredOffset(camera, in: scrolled, items: shifted, id: \.self) == 825)
        let shorter = Viewport(offset: 0, contentHeight: 1016, height: 500, count: 50, columns: 5, tileWidth: 120)!
        precondition(history.restoredOffset(camera, in: shorter, items: Array(photos.suffix(50)), id: \.self) == 516)
        history.remember(camera, in: shorter, items: Array(photos.suffix(50)), id: \.self)
        precondition(history.restoredOffset(camera, in: scrolled, items: photos, id: \.self) == nil)
        print("Independent grid offsets, partial rows, zoom, reordering, shorter grids and returning to top verified")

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
        let nested = root.appendingPathComponent("nested/deeper", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data([3, 4]).write(to: nested.appendingPathComponent("B1.CR3"))
        try Data([5, 6]).write(to: nested.appendingPathComponent("clip.MOV"))
        let files = try PhotoFolder.contents(of: root)
        precondition(files.map { String($0.path.dropFirst(root.path.count + 1)) } == [
            "A1.HEIC", "A2.RAF", "A10.RAF", "A11.JPG", "nested/deeper/B1.CR3"
        ])
        let directories = try PhotoFolder.directories(of: root)
        precondition(directories.map { String($0.path.dropFirst(root.path.count + 1)) } == [
            "nested", "nested/deeper", "not-a-file.RAF"
        ])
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
        var device = DeviceCatalog(id: "A", name: "Camera")
        let otherCapture = CameraReceipts.Capture(device: "A", folder: "101", name: "A1.HEIC", bytes: 2, date: Date())
        device.merge([capture, second, capture, otherCapture])
        precondition(device.slots.count == 2 && device.selected.isEmpty)
        let old = device.slots[0].id, new = device.slots[1].id
        precondition(device.pendingIndices(available: [old,new], copying: nil).isEmpty)
        precondition(!device.choose([old], available: []) && device.selected.isEmpty)
        precondition(device.choose([old,new], available: [old,new]))
        precondition(device.pendingIndices(available: [old,new], copying: old) == [1])
        device.slots[0].local = files[0]
        device.selected = []
        precondition(device.choose([old], available: []) && device.pendingIndices(available: [], copying: nil).isEmpty)
        device.merge([otherCapture])
        precondition(device.slots.map(\.id) == [new, old] && device.slots[1].local == files[0])
        let restoredDevice = try JSONDecoder().decode(DeviceCatalog.self,from: JSONEncoder().encode(device))
        precondition(restoredDevice.selected == [old] && restoredDevice.slots[0].id == new)
        let union = LibraryGrid.files(folders: [files, files], imported: [files[0],ledger], library: files)
        precondition(union == files + [ledger])
        print("Per-device selection, offline availability, stable card identities and combined grid verified")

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
