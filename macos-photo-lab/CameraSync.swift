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

    func remove(_ ids: Set<UUID>) throws {
        var failure: Error?
        for id in ids {
            do { try FileManager.default.removeItem(at: root.appendingPathComponent(id.uuidString + ".jpg")) }
            catch CocoaError.fileNoSuchFile { continue }
            catch { failure = error }
        }
        if let failure { throw failure }
    }

    func store(_ id: UUID, data: Data?, file: URL?) throws -> NSImage? {
        let source = data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
            ?? file.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 512]
        let bitmap = source.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }
            ?? file.flatMap { NativePipeline.embeddedThumbnailBitmap($0) }
        guard let bitmap else { return nil }
        return try store(id, image: bitmap)
    }

    func store(_ id: UUID, image: CGImage) throws -> NSImage? {
        guard let bytes = NSBitmapImageRep(cgImage: image).representation(using: .jpeg,
                  properties: [.compressionFactor: 0.87]) else { return nil }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try bytes.write(to: root.appendingPathComponent(id.uuidString + ".jpg"), options: .atomic)
        return NSImage(cgImage: image, size: .zero)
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
    private var gridRange = GridSelectionRange<UUID>()
    var keyboardTarget: UUID? { gridRange.keyboardTarget }
    private var live: [UUID: CameraPhoto] = [:]
    private var mounted: [UUID: URL] = [:]
    private(set) var available = Set<UUID>()
    private(set) var indices: [UUID: Int] = [:]
    private(set) var camera: ICCameraDevice?
    @Published private(set) var catalogs: [String: DeviceCatalog] = [:]
    @Published private(set) var hiddenCameras = Set<String>()
    @Published private(set) var hiddenVolumes = Set<URL>()
    private var localPreviews: [URL: UUID] = [:]
    private(set) var localCaptureDates: [URL: Date] = [:]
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
        browser.onThumbnail = { [weak self] camera, item, image in
            guard let self, camera === self.camera, let image,
                  let id = self.live.first(where: { $0.value.file === item })?.key else { return }
            let token = self.generation
            Task { @MainActor in
                guard token == self.generation, self.indices[id] != nil, self.thumbnail(id) == nil else { return }
                do {
                    guard let cached = try await self.previews.store(id, image: image), token == self.generation else { return }
                    self.thumbnails.setObject(cached, forKey: id as NSUUID)
                    if self.thumbnailRequests.inCarousel(id) { self.carouselPreviews[id] = cached }
                    self.thumbnailReady.send(id)
                    if self.selected.contains(id) || self.thumbnailRequests.inCarousel(id) { self.thumbnailChanged?(id) }
                } catch { self.notice?("Cannot cache device preview. " + error.localizedDescription) }
            }
        }
        browser.onDisconnect = { [weak self] in
            guard let self, self.camera != nil else { return }
            self.endSession()
            self.disconnected?()
        }
        browser.onConnect = { [weak self] device in
            guard let self, self.ready else { return }
            self.hiddenCameras.remove(device.studioID)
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
            let restored = try await Task.detached(priority: .utility) { () -> [String: DeviceCatalog]? in
                guard FileManager.default.fileExists(atPath: url.path) else { return nil }
                return try JSONDecoder().decode([String: DeviceCatalog].self, from: Data(contentsOf: url))
            }.value
            var saved = restored ?? [:]
            // Only migrate pre-catalog installs. Receipts also outlive removed devices.
            if restored == nil {
                for (id, captures) in await receipts.knownCameras() {
                    var device = DeviceCatalog(id: id, name: "USB Camera")
                    device.merge(captures.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) })
                    saved[id] = device
                }
            }
            for (id, var device) in saved {
                let found = await receipts.existing(device.slots.map(\.capture))
                for i in device.slots.indices { device.slots[i].local = found[i] }
                if let name = browser.cameras.first(where: { $0.studioID == id })?.name { device.name = name }
                saved[id] = device
            }
            catalogs = saved
            indexLocalPreviews()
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

    private func indexLocalPreviews() {
        localPreviews.removeAll(keepingCapacity: true)
        localCaptureDates.removeAll(keepingCapacity: true)
        for device in catalogs.values {
            for slot in device.slots {
                if let url = slot.local {
                    localPreviews[url] = slot.id
                    localCaptureDates[url] = slot.capture.date
                }
            }
        }
    }

    @MainActor func removeVolume(_ volume: URL) async {
        hiddenVolumes.insert(volume)
        let keys = catalogs.values.compactMap { device -> String? in
            guard let folder = device.folder,
                  folder.path == volume.path || folder.path.hasPrefix(volume.path + "/") else { return nil }
            return device.id
        }
        await removeDevices(Set(keys))
    }

    @MainActor func removeDevices(_ keys: Set<String>) async {
        guard ready, !keys.isEmpty else { return }
        if let activeID, keys.contains(activeID) { reset() }
        let ids = Set(keys.compactMap { catalogs[$0] }.flatMap { $0.slots.map(\.id) })
        hiddenCameras.formUnion(keys.filter { !$0.hasPrefix("folder:") })
        for key in keys { catalogs.removeValue(forKey: key) }
        indexLocalPreviews()
        thumbnailRequests.remove(ids)
        for id in ids {
            carouselPreviews[id] = nil
            thumbnails.removeObject(forKey: id as NSUUID)
        }
        save()
        changed?()
        do { try await previews.remove(ids) }
        catch { notice?("Couldn’t delete all cached device previews. " + error.localizedDescription) }
    }

    private func endSession() {
        generation = UUID()
        thumbnailTask?.cancel()
        thumbnailTask = nil
        thumbnailRequests = CameraThumbnailRequests()
        carouselPreviews.removeAll()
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
        gridRange = .init()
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
        hiddenVolumes.remove(url)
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
        indexLocalPreviews()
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
        let allowed = device.choose(ids, available: available)
        if allowed { gridRange = .init(first, through: ids.last, preserving: selected) }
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
        if range, let anchor = gridRange.anchor, let start = indices[anchor] {
            allowed = device.choose(device.slots[min(start,index)...max(start,index)].map(\.id), available: available)
            if allowed { gridRange = .init(anchor, through: id, preserving: selected) }
        } else {
            if device.selected.remove(id) == nil { allowed = device.choose([id], available: available) }
            if allowed { gridRange = .init(id, preserving: selected) }
        }
        if !allowed { reconnect?(device.name) }
        catalogs[key] = device
        selectionChanged()
    }

    func extendSelection(_ direction: Int) {
        var range = gridRange
        guard let key = activeID, var device = active,
              let next = range.step(direction, in: device.slots.map(\.id), selected: device.selected),
              let target = range.keyboardTarget, let index = indices[target] else { return }
        if scanning && device.slots[index].local == nil { return }
        if !device.choose([target], available: available) { reconnect?(device.name); return }
        gridRange = range
        device.selected = next
        catalogs[key] = device
        selectionChanged()
    }

    func selectAll(_ all: Bool) {
        guard let key = activeID, var device = active else { return }
        gridRange = .init()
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
        for url in urls { localPreviews[url] = nil; localCaptureDates[url] = nil }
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
                    await record(slot.capture, url: url, slotID: slot.id)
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

    @MainActor func record(_ capture: Capture, url: URL, name: String? = nil, slotID: UUID? = nil) async {
        do { try await receipts.record(capture, url: url) }
        catch { notice?("Copy saved. Could not record camera history. " + error.localizedDescription) }
        let key = capture.device
        // A copy in flight may finish after its catalog has been removed.
        let index = catalogs[key]?.slots.firstIndex(where: { $0.capture == capture })
        if let slotID {
            guard let index, catalogs[key]?.slots[index].id == slotID else { return }
        }
        if slotID == nil { hiddenCameras.remove(key) }
        if catalogs[key] == nil { catalogs[key] = DeviceCatalog(id: key, name: name ?? "USB Camera") }
        if let i = index {
            if let old = catalogs[key]?.slots[i].local {
                localPreviews[old] = nil
                localCaptureDates[old] = nil
            }
            catalogs[key]?.slots[i].local = url
            localPreviews[url] = catalogs[key]?.slots[i].id
        } else {
            let slot = Slot(id: UUID(), capture: capture, local: url)
            catalogs[key]?.slots.append(slot)
            localPreviews[url] = slot.id
        }
        localCaptureDates[url] = capture.date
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
    // Keep just the visible neighborhood resident while the rest of a large
    // card cycles through the bounded grid cache.
    private var carouselPreviews: [UUID: NSImage] = [:]
    func thumbnail(_ id: UUID) -> NSImage? { carouselPreviews[id] ?? thumbnails.object(forKey: id as NSUUID) }
    func previewID(for url: URL) -> UUID? { localPreviews[url] }
    func thumbnail(for url: URL) -> NSImage? { localPreviews[url].flatMap(thumbnail) }

    func requestThumbnails(_ ids: [UUID]) {
        var visible: [UUID: NSImage] = [:]
        for id in ids { visible[id] = thumbnail(id) }
        carouselPreviews = visible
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
                guard thumbnail(id) == nil else { continue }
                // Other devices' verified local copies can use disk previews
                // without activating their catalog or opening a camera session.
                var image = await previews.read(id)
                if image == nil, token == generation, let index = indices[id] {
                    let source = slots[index].local ?? mounted[id]
                    do {
                        if let source { image = try await previews.store(id, data: nil, file: source) }
                        if image == nil, token == generation, let photo = live[id] {
                            // Some cameras return no data through the block API
                            // and deliver their preview through the device delegate.
                            photo.file.requestThumbnail()
                            if let data = try? await photo.file.requestThumbnailData(options: nil), token == generation {
                                image = try await previews.store(id, data: data, file: nil)
                            }
                        }
                    } catch { notice?("Cannot cache device preview. " + error.localizedDescription) }
                }
                guard token == generation, indices[id] != nil || thumbnailRequests.inCarousel(id), let image else { continue }
                thumbnails.setObject(image, forKey: id as NSUUID)
                if thumbnailRequests.inCarousel(id) { carouselPreviews[id] = image }
                thumbnailReady.send(id)
                if selected.contains(id) || thumbnailRequests.inCarousel(id) { thumbnailChanged?(id) }
            }
        }
    }
}
