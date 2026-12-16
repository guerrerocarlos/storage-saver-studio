import Foundation

enum PhotoCollection: Equatable {
    case all, imports, camera, folder(URL)
}

/// Grid membership is independent of the multi-selection used to edit photos together.
struct PhotoFolder: Codable, Equatable, Identifiable {
    let url: URL
    var selected: Set<URL> = []
    var id: URL { url }

    static func contents(of folder: URL) throws -> [URL] {
        let files = try FileManager.default.contentsOfDirectory(at: folder,
            includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        return files.filter {
            PhotoSource.isPhoto($0) && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }.map(\.standardizedFileURL).sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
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

/// A priority change never interrupts the PTP request already in flight.
struct CameraCopyOrder {
    private var remaining: Set<Int>
    private var cursor = 0
    private var priority: Int?
    var count: Int { remaining.count }

    init(_ indices: [Int]) { remaining = Set(indices) }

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
        guard !capture.device.isEmpty, capture.date != nil,
              let value = receipt(url, bytes: capture.bytes) else { return }
        read()
        records?[capture] = value
        try FileManager.default.createDirectory(at: manifest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(records).write(to: manifest, options: .atomic)
    }
}
