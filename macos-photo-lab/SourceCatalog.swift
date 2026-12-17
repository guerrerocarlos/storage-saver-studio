import Foundation

enum PhotoCollection: Equatable {
    case all, camera, folder(URL), volume(root: URL, directory: URL)

    var driveRoot: URL? {
        if case .volume(let root, _) = self { return root }
        return nil
    }
}

/// One Finder-style directory listing. Only the middle run of photo tiles
/// participates in range selection, editing and export.
struct DriveListing {
    struct Entry {
        enum Kind { case folder, photo, other }
        let url: URL
        let kind: Kind
    }
    private(set) var items: [Entry] = []
    private(set) var photos: [URL] = []

    static func read(_ directory: URL) throws -> Self {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey]
        let urls = try FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
        var folders = [URL](), photos = [URL](), other = [URL]()
        for url in urls.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            guard let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink != true else { continue }
            let item = url.standardizedFileURL
            if values.isDirectory == true && values.isPackage != true { folders.append(item) }
            else if values.isRegularFile == true && PhotoSource.isPhoto(item) { photos.append(item) }
            else { other.append(item) }
        }
        let items = folders.map { Entry(url: $0, kind: .folder) }
            + photos.map { Entry(url: $0, kind: .photo) }
            + other.map { Entry(url: $0, kind: .other) }
        return Self(items: items, photos: photos)
    }

    func canPin(_ url: URL, in directory: URL) -> Bool {
        url == directory || items.contains { $0.kind == .folder && $0.url == url }
    }
}

/// The moving end follows mouse ranges as well as keyboard repeats.
/// Reversing direction only removes photos added by this range.
struct GridSelectionRange<ID: Hashable> {
    private(set) var anchor: ID?
    private var end: ID?
    private var prior: Set<ID> = []
    private(set) var keyboardTarget: ID?

    init(_ start: ID? = nil, through last: ID? = nil, preserving selected: Set<ID> = []) {
        anchor = start
        end = last ?? start
        prior = selected
    }

    mutating func step(_ direction: Int, in order: [ID], selected: Set<ID>) -> Set<ID>? {
        guard !order.isEmpty, direction == 1 || direction == -1 else { return nil }
        if anchor.map(selected.contains) != true || end.map(selected.contains) != true {
            let edge = direction > 0 ? order.last(where: selected.contains) : order.first(where: selected.contains)
            self = Self(edge, preserving: selected)
        }
        guard let anchor, let end, let start = order.firstIndex(of: anchor),
              let current = order.firstIndex(of: end) else {
            let first = order[direction > 0 ? 0 : order.count - 1]
            self = Self(first, preserving: selected)
            keyboardTarget = first
            return selected.union([first])
        }
        let next = current + direction
        guard order.indices.contains(next) else { return nil }
        var result = selected
        if abs(next - start) < abs(current - start), !prior.contains(end) { result.remove(end) }
        self.end = order[next]
        keyboardTarget = order[next]
        result.insert(order[next])
        return result
    }
}

/// The gesture reports a scale relative to its start. Only commit it once,
/// so intermediate pinch frames do not compound or invalidate the editor.
struct FolderGridZoom {
    static let spacing: CGFloat = 12
    static let inset: CGFloat = 14
    private(set) var scale: CGFloat = 1

    func scaled(by factor: CGFloat) -> CGFloat {
        guard factor.isFinite, factor > 0 else { return scale }
        return min(2.5, max(0.5, scale * factor))
    }

    mutating func magnify(by factor: CGFloat) { scale = scaled(by: factor) }

    mutating func step(inward: Bool) { magnify(by: inward ? 1.25 : 0.8) }

    func layout(available: CGFloat, pinch: CGFloat = 1) -> (columns: Int, width: CGFloat) {
        // Match the original adaptive grid at 100%. Fixed widths between
        // column changes make even small trackpad movements visible.
        let space = max(1, available)
        let baseline = max(1, Int((space + Self.spacing) / (150 + Self.spacing)))
        let normal = min(250, (space + Self.spacing) / CGFloat(baseline) - Self.spacing)
        let width = min(space, normal * scaled(by: pinch))
        let columns = max(1, Int(((space + Self.spacing) / (width + Self.spacing)).nextUp))
        return (columns, width)
    }
}

/// Per-window scroll history. Recording a scroll must not republish the editor.
final class GridScrollHistory {
    enum Source: Hashable { case all, folder(URL), drive(URL), device(String) }
    private struct Location {
        let item: AnyHashable
        let index: Int
        let view: Viewport
    }
    private var locations: [Source: Location] = [:]

    /// All tiles share a height. Measure the actual row stride so changing
    /// zoom, window width or the number of columns preserves partial rows.
    struct Viewport: Equatable {
        let offset: CGFloat
        let limit: CGFloat
        let stride: CGFloat
        let columns: Int
        let tileWidth: CGFloat

        init?(offset: CGFloat, contentHeight: CGFloat, height: CGFloat, count: Int, columns: Int, tileWidth: CGFloat) {
            guard count > 0, columns > 0, height > 0, contentHeight > 2 * FolderGridZoom.inset else { return nil }
            self.columns = columns
            self.tileWidth = tileWidth
            let rows = (count + columns - 1) / columns
            stride = (contentHeight - 2 * FolderGridZoom.inset + FolderGridZoom.spacing) / CGFloat(rows)
            limit = max(0, contentHeight - height)
            self.offset = min(limit, max(0, offset))
        }
    }

    func remember<Item, ID: Hashable>(_ source: Source, in view: Viewport, items: [Item], id: KeyPath<Item, ID>) {
        guard view.offset > 0 else { locations[source] = nil; return }
        let row = view.offset / view.stride
        let index = Int(row) * view.columns
        guard items.indices.contains(index) else { return }
        locations[source] = Location(item: items[index][keyPath: id], index: index, view: view)
    }

    func restoredOffset<Item, ID: Hashable>(_ source: Source, in view: Viewport, items: [Item],
                                            id: KeyPath<Item, ID>) -> CGFloat? {
        guard let saved = locations[source], let item = saved.item.base as? ID else { return nil }
        let unchanged = items.indices.contains(saved.index) && items[saved.index][keyPath: id] == item
        // LazyVGrid can revise its estimated height by one spacing interval
        // near the last row. Keep the exact offset until the layout changes.
        let previous = saved.view
        let offset = min(view.limit, previous.offset)
        if unchanged, previous.columns == view.columns, previous.tileWidth == view.tileWidth { return offset }
        let index = unchanged ? saved.index : items.firstIndex { $0[keyPath: id] == item }
        guard let index else { return offset }
        let fraction = (previous.offset / previous.stride).truncatingRemainder(dividingBy: 1)
        let row = CGFloat(index / view.columns) + fraction
        return min(view.limit, row * view.stride)
    }
}

/// Grid membership is independent of the multi-selection used to edit photos together.
struct PhotoFolder: Codable, Equatable, Identifiable {
    let url: URL
    var selected: Set<URL> = []
    var importSelected: Bool?
    var id: URL { url }

    static func contents(of folder: URL) throws -> [URL] {
        let manager = FileManager.default
        var pending = [folder]
        var photos: [URL] = []
        while let directory = pending.popLast() {
            let children = try manager.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants])
            for child in children {
                let values = try child.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
                guard values.isSymbolicLink != true else { continue }
                if values.isDirectory == true {
                    pending.append(child)
                } else if values.isRegularFile == true && PhotoSource.isPhoto(child) {
                    photos.append(child.standardizedFileURL)
                }
            }
        }
        return photos.sorted {
            let order = $0.path.localizedStandardCompare($1.path)
            return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
        }
    }

    mutating func toggle(_ url: URL, in files: [URL], anchor: URL?) {
        if let anchor, let a = files.firstIndex(of: anchor), let b = files.firstIndex(of: url) {
            selected.formUnion(files[min(a,b)...max(a,b)])
        } else if !selected.insert(url).inserted {
            selected.remove(url)
        }
    }
}

/// Refreshing one viewport must not drop outstanding requests from the other.
/// A single worker drains the latest visible IDs, starting with the carousel.
struct CameraThumbnailRequests {
    private var carousel: [UUID] = []
    private var grid: [UUID] = []
    private var pending: [UUID] = []
    var isEmpty: Bool { pending.isEmpty }
    func inCarousel(_ id: UUID) -> Bool { carousel.contains(id) }
    func wants(_ id: UUID) -> Bool { inCarousel(id) || grid.contains(id) }

    mutating func localCopyReady(_ id: UUID) {
        guard wants(id), !pending.contains(id) else { return }
        if inCarousel(id) { pending.append(id) }
        else { pending.insert(id, at: 0) }
    }

    mutating func remove(_ ids: Set<UUID>) {
        carousel.removeAll(where: ids.contains)
        grid.removeAll(where: ids.contains)
        pending.removeAll(where: ids.contains)
    }

    mutating func setCarousel(_ ids: [UUID]) {
        guard carousel != ids else { return }
        carousel = ids
        refresh()
    }

    mutating func setGrid(_ ids: [UUID]) {
        guard grid != ids else { return }
        grid = ids
        refresh()
    }

    mutating func refresh() {
        var seen = Set<UUID>()
        pending = (carousel + grid).filter { seen.insert($0).inserted }.reversed()
    }

    mutating func next() -> UUID? { pending.popLast() }
}

/// A priority change never interrupts the PTP request already in flight.
struct CameraCopyOrder {
    private var remaining: Set<Int>
    private var cursor = 0
    private var priority: Int?
    var count: Int { remaining.count }

    init(_ indices: [Int]) {
        remaining = Set(indices)
        cursor = indices.min() ?? 0
    }

    mutating func prioritize(_ index: Int) {
        priority = remaining.contains(index) ? index : nil
    }

    mutating func next() -> Int? {
        if let priority {
            self.priority = nil
            return remaining.remove(priority)
        }
        guard !remaining.isEmpty else { return nil }
        while !remaining.contains(cursor) { cursor += 1 }
        return remaining.remove(cursor)
    }

    mutating func retry(_ index: Int) {
        remaining.insert(index)
        cursor = min(cursor, index)
        priority = index
    }
}

/// Persist only verified copies. Discard stale receipts when the local file
/// was moved, replaced or changed. Never use a receipt as a destination path.
actor CameraReceipts {
    struct Capture: Hashable, Codable {
        let device: String
        let folder: String
        let name: String
        let bytes: Int64
        let date: Date?
    }
    private struct Receipt: Codable {
        let url: URL
        let modified: Date
        let fileNumber: UInt64
    }
    private let manifest: URL
    private var records: [Capture: Receipt]?

    init(manifest: URL = URL.applicationSupportDirectory.appending(path: "Storage Saver Studio/Camera Copies.json")) {
        self.manifest = manifest
    }

    private func read() {
        if records == nil {
            records = (try? JSONDecoder().decode([Capture: Receipt].self, from: Data(contentsOf: manifest))) ?? [:]
        }
    }

    private func receipt(_ url: URL, bytes: Int64) -> Receipt? {
        guard let info = try? FileManager.default.attributesOfItem(atPath: url.path),
              info[.type] as? FileAttributeType == .typeRegular,
              (info[.size] as? NSNumber)?.int64Value == bytes,
              let date = info[.modificationDate] as? Date,
              let number = info[.systemFileNumber] as? NSNumber else { return nil }
        return Receipt(url: url, modified: date, fileNumber: number.uint64Value)
    }

    func knownCameras() -> [String: [Capture]] {
        read()
        return Dictionary(grouping: (records ?? [:]).keys.filter { !$0.device.hasPrefix("folder:") }, by: \.device)
    }

    func existing(_ captures: [Capture]) -> [Int: URL] {
        read()
        var result: [Int: URL] = [:]
        for (index, capture) in captures.enumerated() {
            guard let old = records?[capture], let now = receipt(old.url, bytes: capture.bytes),
                  old.modified == now.modified, old.fileNumber == now.fileNumber else { continue }
            result[index] = old.url
        }
        return result
    }

    func record(_ capture: Capture, url: URL) throws {
        guard !capture.device.isEmpty,
              let value = receipt(url, bytes: capture.bytes) else { return }
        read()
        records?[capture] = value
        try FileManager.default.createDirectory(at: manifest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(records).write(to: manifest, options: .atomic)
    }
}

/// Device identity and grid membership survive disconnects. The transient
/// ImageCaptureCore objects are kept separately and never serialized.
struct DeviceCatalog: Codable, Identifiable {
    typealias Capture = CameraReceipts.Capture
    struct Slot: Codable, Identifiable {
        let id: UUID
        let capture: Capture
        var local: URL?
    }

    let id: String
    var name: String
    var folder: URL?
    var slots: [Slot] = []
    var selected: Set<UUID> = []

    static func key(for folder: URL) -> String { "folder:" + folder.standardizedFileURL.path }

    // Keep earlier cards visible. Only a matching capture from the current
    // catalog can be downloaded, even when the camera reuses filenames.
    mutating func merge(_ captures: [Capture], onMatch: (Int, UUID) -> Void = { _, _ in }) {
        var previous = Dictionary(uniqueKeysWithValues: slots.map { ($0.capture, $0) })
        var seen = Set<Capture>()
        var merged = captures.enumerated().compactMap { index, capture -> Slot? in
            guard capture.device == id, seen.insert(capture).inserted else { return nil }
            let slot = previous.removeValue(forKey: capture) ?? Slot(id: UUID(), capture: capture)
            onMatch(index, slot.id)
            return slot
        }
        merged.append(contentsOf: slots.filter { previous[$0.capture] != nil })
        slots = merged
    }

    func selectedIndices(using indices: [UUID: Int]) -> [Int] {
        if selected.count < slots.count / 4 {
            return selected.compactMap { indices[$0] }.sorted()
        }
        return slots.indices.filter { selected.contains(slots[$0].id) }
    }

    func pendingIndices(available: Set<UUID>, copying: UUID?, indices: [UUID: Int]) -> [Int] {
        selectedIndices(using: indices).filter {
            let slot = slots[$0]
            return slot.local == nil && slot.id != copying && available.contains(slot.id)
        }
    }

    // Offline photos stay clickable so the caller can explain how to import.
    @discardableResult
    mutating func choose(_ ids: [UUID], available: Set<UUID>, indices: [UUID: Int]) -> Bool {
        var allowed = true
        for id in ids {
            guard let i = indices[id], slots[i].local != nil || available.contains(id) else {
                allowed = false
                continue
            }
            selected.insert(id)
        }
        return allowed
    }

    static func scan(_ folder: URL, device: String) throws -> [(Capture, URL)] {
        let volume = try folder.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString ?? ""
        return try PhotoFolder.contents(of: folder).compactMap { url in
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink != true, let bytes = values.fileSize, bytes > 0 else { return nil }
            return (Capture(device: device, folder: volume, name: url.lastPathComponent,
                            bytes: Int64(bytes), date: values.contentModificationDate), url)
        }
    }
}

enum LibraryGrid {
    static func files(folders: [[URL]], imported: [URL], library: [URL]) -> [URL] {
        var seen = Set<URL>()
        return (folders.flatMap { $0 } + imported + library).filter { seen.insert($0).inserted }
    }
}

/// A drag previews an inclusive interval in reading order. Reversing direction
/// changes the endpoint without committing intermediate files to the importer.
struct PhotoGridDrag {
    let start: Int
    private(set) var end: Int
    init(start: Int) { self.start = start; end = start }
    var range: ClosedRange<Int> { min(start, end)...max(start, end) }
    mutating func move(to index: Int) { end = index }
}
