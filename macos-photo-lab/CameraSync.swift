import AppKit
import ImageCaptureCore
import Combine
import ImageIO

extension ICCameraDevice {
    var studioID: String {
        uuidString ?? persistentIDString ?? serialNumberString ?? "usb-" + (name ?? "Camera")
    }
}

extension CameraPhoto {
    func capture(device: String) -> CameraReceipts.Capture {
        .init(device: device, folder: file.parentFolder?.name ?? "", name: name, bytes: bytes, date: date)
    }
}

/// Only thumbnail data and metadata go here. Full originals live in Pictures.
actor DevicePreviews {
    let root: URL
    init(root: URL = URL.applicationSupportDirectory.appending(path: "Storage Saver Studio/Device Previews")) {
        self.root = root
    }

    func read(_ id: UUID) -> NSImage? {
        let path = root.appendingPathComponent(id.uuidString + ".jpg")
        guard let bytes = try? Data(contentsOf: path) else { return nil }
        return NSImage(data: bytes)
    }

    func store(_ id: UUID, data: Data?, file: URL?) throws -> NSImage? {
        let source = data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
            ?? file.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 512]
        guard let source, let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let bytes = NSBitmapImageRep(cgImage: bitmap).representation(using: .jpeg,
                  properties: [.compressionFactor: 0.87]) else { return nil }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try bytes.write(to: root.appendingPathComponent(id.uuidString + ".jpg"), options: .atomic)
        return NSImage(cgImage: bitmap, size: .zero)
    }
}

/// A single live session feeds a persistent, per-device catalog. Selections,
/// verified copies and cached thumbnails each have independent lifetimes.
final class CameraSync: ObservableObject {
    typealias Slot = DeviceCatalog.Slot
    typealias Capture = DeviceCatalog.Capture
    let browser = CameraBrowser()
    private let receipts: CameraReceipts
    private let previews: DevicePreviews
    private let manifest: URL
    private let destination: URL
    private let writer = DispatchQueue(label: "Studio.device-catalog", qos: .utility)
    private var generation = UUID()
    private var order = CameraCopyOrder([])
    private var copying: UUID?
    private var running = false
    private var anchor: UUID?
    private var live: [UUID: CameraPhoto] = [:]
    private var mounted: [UUID: URL] = [:]
    private(set) var available = Set<UUID>()
    private(set) var indices: [UUID: Int] = [:]
    private(set) var camera: ICCameraDevice?
    @Published private(set) var catalogs: [String: DeviceCatalog] = [:]
    @Published private(set) var activeID: String?
    @Published private(set) var ready = false
    @Published private(set) var scanning = false
    @Published private(set) var cachingPreviews = false
    @Published private(set) var paused = false
    @Published private(set) var transferring = false
    @Published private(set) var error: String?
    var active: DeviceCatalog? { activeID.flatMap { catalogs[$0] } }
    var slots: [Slot] { active?.slots ?? [] }
    var selected: Set<UUID> { active?.selected ?? [] }
    var pending: Bool { transferring || order.count > 0 }
    var selectedSlots: [Slot] {
        let ids = selected
        return slots.filter { ids.contains($0.id) && ($0.local != nil || available.contains($0.id)) }
    }
    var imported: [URL] {
        catalogs.values.sorted { $0.name < $1.name }.flatMap { $0.slots.compactMap(\.local) }
    }

    var register: (([URL]) async -> Void)?
    var changed: (() -> Void)?
    var disconnected: (() -> Void)?
    var notice: ((String) -> Void)?
    var reconnect: ((String) -> Void)?

    init(root: URL = URL.applicationSupportDirectory.appending(path: "Storage Saver Studio"),
         destination: URL = CameraImport.destination) {
        self.destination = destination
        manifest = root.appendingPathComponent("Devices.json")
        receipts = CameraReceipts(manifest: root.appendingPathComponent("Camera Copies.json"))
        previews = DevicePreviews(root: root.appendingPathComponent("Device Previews"))
    }

    func discover() {
        browser.onCatalog = { [weak self] camera, photos in self?.catalog(camera, photos) }
        browser.onDisconnect = { [weak self] in
            guard let self, self.camera != nil else { return }
            self.endSession()
            self.disconnected?()
        }
        browser.onConnect = { [weak self] device in
            guard let self, self.ready else { return }
            if let name = device.name, self.catalogs[device.studioID] != nil {
                self.catalogs[device.studioID]?.name = name
                self.save()
            }
            if self.activeID == device.studioID, self.camera == nil { self.open(device) }
        }
        browser.discover()
        Task { @MainActor in await restore() }
    }

    @MainActor func restore() async {
        do {
            let url = manifest
            var saved = try await Task.detached(priority: .utility) {
                guard FileManager.default.fileExists(atPath: url.path) else { return [String: DeviceCatalog]() }
                return try JSONDecoder().decode([String: DeviceCatalog].self, from: Data(contentsOf: url))
            }.value
            // Migrate copies made before the sidebar kept device catalogs.
            for (id, captures) in await receipts.knownCameras() where saved[id] == nil {
                var device = DeviceCatalog(id: id, name: "USB Camera")
                device.merge(captures.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) })
                saved[id] = device
            }
            for (id, var device) in saved {
                let found = await receipts.existing(device.slots.map(\.capture))
                for i in device.slots.indices { device.slots[i].local = found[i] }
                if let name = browser.cameras.first(where: { $0.studioID == id })?.name { device.name = name }
                saved[id] = device
            }
            catalogs = saved
            ready = true
            save()
            changed?()
        } catch {
            notice?("Cannot restore the device library. " + error.localizedDescription)
        }
    }

    private func save() {
        let snapshot = catalogs, url = manifest
        writer.async { [weak self] in
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
            } catch {
                DispatchQueue.main.async { self?.notice?("Cannot save the device library. " + error.localizedDescription) }
            }
        }
    }
    func flush() { writer.sync {} }

    private func endSession() {
        generation = UUID()
        thumbnailTask?.cancel()
        thumbnailTask = nil
        thumbnailRequests = CameraThumbnailRequests()
        warm.removeAll()
        cachingPreviews = false
        live = [:]; mounted = [:]; available = []
        camera = nil
        scanning = false
        order = CameraCopyOrder([])
        paused = false
        error = nil
        browser.stop()
        changed?()
    }

    func reset() {
        endSession()
        activeID = nil
        indices = [:]
    }

    private func activate(_ id: String, name: String, folder: URL? = nil) {
        endSession()
        anchor = nil
        if catalogs[id] == nil { catalogs[id] = DeviceCatalog(id: id, name: name, folder: folder) }
        catalogs[id]?.name = name
        activeID = id
        indexSlots()
        save()
    }

    private func indexSlots() {
        indices = Dictionary(uniqueKeysWithValues: slots.enumerated().map { ($1.id, $0) })
    }

    func open(_ device: ICCameraDevice) {
        guard ready, camera !== device else { return }
        activate(device.studioID, name: device.name ?? "USB Camera")
        camera = device
        scanning = true
        browser.select(device)
    }

    func openOffline(_ id: String) {
        guard let saved = catalogs[id] else { return }
        activate(id, name: saved.name)
        changed?()
        registerSelection()
    }

    func openFolder(_ folder: URL) {
        let id = DeviceCatalog.key(for: folder)
        activate(id, name: folder.lastPathComponent, folder: folder)
        scanning = true
        let token = generation
        Task { @MainActor in
            do {
                let files = try await Task.detached(priority: .utility) { try DeviceCatalog.scan(folder, device: id) }.value
                guard generation == token else { return }
                await install(files.map(\.0), photos: [:], files: Dictionary(uniqueKeysWithValues: files), token: token)
            } catch {
                guard generation == token else { return }
                scanning = false
                self.error = error.localizedDescription
                registerSelection()
                disconnected?()
            }
        }
    }

    func volumeChanged(_ url: URL, mounted: Bool) {
        guard let folder = active?.folder, folder.path.hasPrefix(url.path + "/") || folder == url else { return }
        if mounted { openFolder(folder) }
        else { endSession(); disconnected?() }
    }

    private func catalog(_ device: ICCameraDevice, _ photos: [CameraPhoto]) {
        guard device === camera, scanning else { return }
        let token = generation
        let captures = photos.map { $0.capture(device: device.studioID) }
        let map = Dictionary(zip(captures, photos), uniquingKeysWith: { first, _ in first })
        Task { @MainActor in await install(captures, photos: map, files: [:], token: token) }
    }

    @MainActor private func install(_ captures: [Capture], photos: [Capture: CameraPhoto],
                                    files: [Capture: URL], token: UUID) async {
        guard generation == token, var device = active else { return }
        device.merge(captures)
        let found = await receipts.existing(device.slots.map(\.capture))
        guard generation == token, scanning else { return }
        device.selected = selected
        for (i, slot) in device.slots.enumerated() {
            device.slots[i].local = found[i]
            live[slot.id] = photos[slot.capture]
            mounted[slot.id] = files[slot.capture]
        }
        available = Set(live.keys).union(mounted.keys)
        catalogs[device.id] = device
        indexSlots()
        scanning = false
        warm = device.slots.map(\.id).reversed()
        cachingPreviews = !warm.isEmpty
        save()
        updateQueue()
        loadThumbnails()
        registerSelection()
    }

    @discardableResult
    func include(_ ids: [UUID]) -> Bool {
        guard let key = activeID, var device = active, let first = ids.first else { return false }
        anchor = first
        let allowed = device.choose(ids, available: available)
        if !allowed { reconnect?(device.name) }
        if device.selected != selected {
            catalogs[key] = device
            selectionChanged()
        }
        return allowed
    }

    func toggle(_ id: UUID, range: Bool) {
        guard let key = activeID, let index = indices[id], var device = active else { return }
        var allowed = true
        if range, let anchor, let start = indices[anchor] {
            allowed = device.choose(device.slots[min(start,index)...max(start,index)].map(\.id), available: available)
        } else {
            anchor = id
            if device.selected.remove(id) == nil { allowed = device.choose([id], available: available) }
        }
        if !allowed { reconnect?(device.name) }
        catalogs[key] = device
        selectionChanged()
    }

    func selectAll(_ all: Bool) {
        guard let key = activeID, var device = active else { return }
        anchor = nil
        if all {
            if !device.choose(device.slots.map(\.id), available: available) { reconnect?(device.name) }
        } else { device.selected = [] }
        catalogs[key] = device
        selectionChanged()
    }

    func setMembership(_ urls: Set<URL>, included: Bool) {
        guard let key = activeID, var device = active else { return }
        for slot in device.slots where slot.local.map(urls.contains) == true {
            if included { device.selected.insert(slot.id) } else { device.selected.remove(slot.id) }
        }
        catalogs[key] = device
        save()
        changed?()
    }

    func missingCopies(_ urls: Set<URL>) {
        for (id, var device) in catalogs {
            let missing = device.slots.indices.filter { device.slots[$0].local.map(urls.contains) == true }
            if missing.isEmpty { continue }
            for index in missing {
                device.slots[index].local = nil
                device.selected.remove(device.slots[index].id)
            }
            catalogs[id] = device
            save()
            if id == activeID { updateQueue() }
        }
    }

    private func selectionChanged() {
        save()
        updateQueue()
        registerSelection()
    }

    private func registerSelection() {
        let urls = selectedSlots.compactMap(\.local)
        if !urls.isEmpty { Task { @MainActor in await register?(urls) } }
    }

    private func updateQueue() {
        order = CameraCopyOrder(active?.pendingIndices(available: available, copying: copying) ?? [])
        changed?()
        run()
    }

    func prioritize(_ id: UUID) {
        guard let index = indices[id], available.contains(id), selected.contains(id) else { return }
        order.prioritize(index)
        if paused { resume() }
    }

    func pause() { paused = true }
    func resume() { paused = false; error = nil; run() }

    static func copyFile(_ source: URL, capture: Capture, to destination: URL) async throws -> URL {
        try await CameraImport.copy(name: capture.name, bytes: capture.bytes, to: destination) { staging in
            let info = try source.resourceValues(forKeys: [.contentModificationDateKey, .isSymbolicLinkKey, .volumeUUIDStringKey])
            guard info.isSymbolicLink != true, info.contentModificationDate == capture.date,
                  (info.volumeUUIDString ?? "") == capture.folder else { throw CocoaError(.fileReadCorruptFile) }
            try FileManager.default.copyItem(at: source, to: staging.appendingPathComponent(capture.name))
            return capture.name
        }
    }

    private func run() {
        guard !running, !paused, order.count > 0 else { return }
        running = true
        let token = generation
        Task { @MainActor in
            defer {
                running = false
                transferring = false
                copying = nil
                if token != generation { updateQueue() }
            }
            while generation == token, !paused, let index = order.next() {
                let slot = slots[index]
                guard selected.contains(slot.id), slot.local == nil else { continue }
                copying = slot.id
                transferring = true
                do {
                    let url: URL
                    if let photo = live[slot.id] { url = try await photo.copy(to: destination) }
                    else if let file = mounted[slot.id] {
                        url = try await Self.copyFile(file, capture: slot.capture, to: destination)
                    } else { continue }
                    await record(slot.capture, url: url)
                    await register?([url])
                    guard token == generation else { return }
                    copying = nil
                    changed?()
                } catch {
                    guard token == generation else { return }
                    if selected.contains(slot.id) { order.retry(index) }
                    paused = true
                    self.error = "Couldn’t copy " + slot.capture.name + ". " + error.localizedDescription
                    notice?(self.error!)
                }
            }
        }
    }

    @MainActor func record(_ capture: Capture, url: URL, name: String? = nil) async {
        do { try await receipts.record(capture, url: url) }
        catch { notice?("Copy saved. Could not record camera history. " + error.localizedDescription) }
        let key = capture.device
        if catalogs[key] == nil { catalogs[key] = DeviceCatalog(id: key, name: name ?? "USB Camera") }
        if let i = catalogs[key]?.slots.firstIndex(where: { $0.capture == capture }) {
            catalogs[key]?.slots[i].local = url
        } else {
            catalogs[key]?.slots.append(Slot(id: UUID(), capture: capture, local: url))
        }
        save()
    }

    private let thumbnails: NSCache<NSUUID, NSImage> = {
        let cache = NSCache<NSUUID, NSImage>()
        cache.countLimit = 128
        return cache
    }()
    private var thumbnailTask: Task<Void, Never>?
    var thumbnailChanged: ((UUID) -> Void)?
    let thumbnailReady = PassthroughSubject<UUID, Never>()
    private var thumbnailRequests = CameraThumbnailRequests()
    private var warm: [UUID] = []
    func thumbnail(_ id: UUID) -> NSImage? { thumbnails.object(forKey: id as NSUUID) }

    func requestThumbnails(_ ids: [UUID]) {
        thumbnailRequests.setCarousel(ids)
        loadThumbnails()
    }

    func requestGridThumbnails(_ ids: [UUID]) {
        thumbnailRequests.setGrid(ids)
        loadThumbnails()
    }

    // Visible photos take precedence, then continue through the entire card.
    private func loadThumbnails() {
        guard thumbnailTask == nil, !thumbnailRequests.isEmpty || !warm.isEmpty else { return }
        let token = generation
        thumbnailTask = Task { @MainActor in
            defer {
                if token == generation {
                    thumbnailTask = nil
                    if cachingPreviews { cachingPreviews = false }
                }
            }
            while token == generation, let id = thumbnailRequests.next() ?? warm.popLast() {
                guard let index = indices[id], thumbnail(id) == nil else { continue }
                let local = slots[index].local
                var image = await previews.read(id)
                if image == nil, token == generation {
                    let source = local ?? mounted[id]
                    do {
                        if let source { image = try await previews.store(id, data: nil, file: source) }
                        if image == nil, token == generation, let photo = live[id] {
                            if let data = try? await photo.file.requestThumbnailData(options: nil) { image = try await previews.store(id, data: data, file: nil) }
                        }
                    } catch { notice?("Cannot cache device preview. " + error.localizedDescription) }
                }
                guard token == generation, let image else { continue }
                thumbnails.setObject(image, forKey: id as NSUUID)
                thumbnailReady.send(id)
                if selected.contains(id) { thumbnailChanged?(id) }
            }
        }
    }
}
