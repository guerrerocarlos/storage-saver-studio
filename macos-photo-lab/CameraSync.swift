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
        .init(device: device, folder: parent, name: name, bytes: bytes, date: date)
    }
}

/// Only thumbnail data and metadata go here. Full originals live in Pictures.
actor DevicePreviews {
    let root: URL
    init(root: URL = URL.applicationSupportDirectory.appending(path: "Storage Saver Studio/Device Previews")) {
        self.root = root
    }

    static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 384
        ] as CFDictionary)
    }

    func read(_ id: UUID) -> NSImage? {
        let path = root.appendingPathComponent(id.uuidString + ".jpg")
        guard let bytes = try? Data(contentsOf: path), let image = Self.decode(bytes) else { return nil }
        return NSImage(cgImage: image, size: .zero)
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
        let bitmap = data.flatMap(Self.decode) ?? file.flatMap { url -> CGImage? in
            if let embedded = NativePipeline.embeddedThumbnailBitmap(url) { return embedded }
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 384
            ] as CFDictionary)
        }
        guard let bitmap else { return nil }
        return try store(id, image: bitmap)
    }

    func store(_ id: UUID, image original: CGImage) throws -> NSImage? {
        // The delegate and embedded-preview fallbacks can ignore the requested size.
        let edge = max(original.width, original.height)
        let image: CGImage
        if edge > 384 {
            let width = max(1, original.width * 384 / edge), height = max(1, original.height * 384 / edge)
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.interpolationQuality = .medium
            context.draw(original, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let scaled = context.makeImage() else { return nil }
            image = scaled
        } else { image = original }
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
    let deviceCopy = DeviceCopy()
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
        guard let device = active else { return [] }
        return device.selectedIndices(using: indices).compactMap { index in
            let slot = device.slots[index]
            return slot.local != nil || available.contains(slot.id) ? slot : nil
        }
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
        deviceCopy.stateChanged = { [weak self] in
            guard let self else { return }
            self.objectWillChange.send()
            if !self.deviceCopy.running { self.run() }
        }
    }

    var copyingCamera: Bool {
        if case .camera = deviceCopy.source { return deviceCopy.running }
        return false
    }

    func copyKey(_ slot: Slot) -> DeviceCopy.Key {
        if let url = mounted[slot.id] { return .file(url) }
        return .capture(slot.capture)
    }

    @MainActor func copyAll(_ source: DeviceCopy.Source, to destination: URL) {
        switch source {
        case .disk(let root):
            deviceCopy.start(source: source, destination: destination) {
                try DeviceCopy.scan(root, destination: destination)
            }
        case .camera(let id):
            guard !scanning, !transferring, let camera, camera === browser.active,
                  camera.studioID == id, camera.hasOpenSession, !browser.photos.isEmpty else { return }
            // Snapshot only live device objects, including unselected photos
            // and those already imported for editing. Never copy offline slots.
            let photos = browser.photos
            deviceCopy.start(source: source, destination: destination) {
                var plan = DeviceCopy.Plan()
                for photo in photos {
                    try Task.checkCancellation()
                    let key = DeviceCopy.Key.capture(photo.capture(device: id))
                    plan.items.append(.init(key: key, name: photo.name, bytes: photo.bytes,
                                            download: photo.download(to:complete:)))
                }
                return plan
            }
        }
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

    // A burst of selections should serialize one catalog, not one per click.
    private var pendingSave: DispatchWorkItem?
    private func save() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.writeCatalog() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250), execute: work)
    }

    private func writeCatalog() {
        pendingSave = nil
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
    func flush() {
        if let pendingSave { pendingSave.cancel(); writeCatalog() }
        writer.sync {}
    }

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
        if copyingCamera { deviceCopy.stop("Camera disconnected or changed") }
        generation = UUID()
        thumbnailTask?.cancel()
        thumbnailTask = nil
        gridDelay?.cancel()
        gridDelay = nil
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
                await install(photos: [], files: files, token: token)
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
        if !mounted && deviceCopy.uses(url) { deviceCopy.stop("Drive disconnected") }
        hiddenVolumes.remove(url)
        guard let folder = active?.folder, folder.path.hasPrefix(url.path + "/") || folder == url else { return }
        if mounted { openFolder(folder) }
        else { endSession(); disconnected?() }
    }

    private func catalog(_ device: ICCameraDevice, _ photos: [CameraPhoto]) {
        guard device === camera else { return }
        // An initially locked phone can report an empty catalog before access.
        guard scanning || (live.isEmpty && !photos.isEmpty) else { return }
        scanning = true
        let token = generation
        Task { @MainActor in await install(photos: photos, files: [], token: token) }
    }

    @MainActor private func install(photos: [CameraPhoto], files: [(Capture, URL)], token: UUID) async {
        guard generation == token, scanning, let previous = active else { return }
        // Only use metadata captured during enumeration here. Avoid doing
        // thousands of ImageCaptureCore property lookups on the UI thread.
        let result = await Task.detached(priority: .userInitiated) { [receipts] in
            var device = previous
            let captures = photos.isEmpty ? files.map(\.0) : photos.map { $0.capture(device: previous.id) }
            var live: [UUID: CameraPhoto] = [:], mounted: [UUID: URL] = [:]
            device.merge(captures) { i, id in
                if photos.isEmpty { mounted[id] = files[i].1 } else { live[id] = photos[i] }
            }
            let found = await receipts.existing(device.slots.map(\.capture))
            var index = [UUID: Int](minimumCapacity: device.slots.count)
            for i in device.slots.indices {
                device.slots[i].local = found[i]
                index[device.slots[i].id] = i
            }
            return (device, index, live, mounted, Set(live.keys).union(mounted.keys))
        }.value
        guard generation == token, scanning else { return }
        var device = result.0
        device.selected = selected
        indices = result.1
        live = result.2
        mounted = result.3
        available = result.4
        catalogs[device.id] = device
        indexLocalPreviews()
        scanning = false
        // Keep automatic offline coverage for small cards. A large device
        // does no speculative I/O, including on a reconnect with disk hits.
        warm = device.slots.count <= Self.thumbnailLimit ? device.slots.map(\.id).reversed() : []
        cachingPreviews = !warm.isEmpty
        if visibleDevice == device.id { thumbnailRequests.setGrid(visibleGrid) }
        thumbnailRequests.refresh()
        save()
        updateQueue()
        loadThumbnails()
        registerSelection()
    }

    @discardableResult
    func include(_ ids: [UUID]) -> Bool {
        guard let key = activeID, var device = active, let first = ids.first else { return false }
        let allowed = device.choose(ids, available: available, indices: indices)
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
            allowed = device.choose(device.slots[min(start,index)...max(start,index)].map(\.id), available: available, indices: indices)
            if allowed { gridRange = .init(anchor, through: id, preserving: selected) }
        } else {
            if device.selected.remove(id) == nil { allowed = device.choose([id], available: available, indices: indices) }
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
        if !device.choose([target], available: available, indices: indices) { reconnect?(device.name); return }
        gridRange = range
        device.selected = next
        catalogs[key] = device
        selectionChanged()
    }

    func selectAll(_ all: Bool) {
        guard let key = activeID, var device = active else { return }
        gridRange = .init()
        if all {
            if !device.choose(device.slots.map(\.id), available: available, indices: indices) { reconnect?(device.name) }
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
        order = CameraCopyOrder(active?.pendingIndices(available: available, copying: copying, indices: indices) ?? [])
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
        guard !running, !paused, !copyingCamera, order.count > 0 else { return }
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
        let index = slotID.flatMap { activeID == key ? indices[$0] : nil }
            ?? catalogs[key]?.slots.firstIndex(where: { $0.capture == capture })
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
        // The device may have supplied no thumbnail. Retry just this tile
        // from its local copy if it is still on screen.
        if let slotID, thumbnail(slotID) == nil {
            thumbnailRequests.localCopyReady(slotID)
            loadThumbnails()
        }
        save()
    }

    private static let thumbnailLimit = 128
    private let thumbnails: NSCache<NSUUID, NSImage> = {
        let cache = NSCache<NSUUID, NSImage>()
        cache.countLimit = CameraSync.thumbnailLimit
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()
    private var thumbnailTask: Task<Void, Never>?
    var thumbnailChanged: ((UUID) -> Void)?
    let thumbnailReady = PassthroughSubject<UUID, Never>()
    private var thumbnailRequests = CameraThumbnailRequests()
    private var warm: [UUID] = []
    // Pin the visible carousel independently of grid cache eviction.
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

    private var gridDelay: Task<Void, Never>?
    private var visibleGrid: [UUID] = []
    private var visibleDevice: String?

    func requestGridThumbnails(_ ids: [UUID]) {
        visibleGrid = ids
        visibleDevice = activeID
        gridDelay?.cancel()
        // Drop stale requests immediately, but wait for scrolling to settle
        // before spending USB bandwidth on a new screenful.
        thumbnailRequests.setGrid([])
        guard !ids.isEmpty else { return }
        gridDelay = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled, let self else { return }
            self.thumbnailRequests.setGrid(ids)
            self.loadThumbnails()
        }
    }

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
                guard token == generation else { return }
                if image == nil, let index = indices[id],
                   cachingPreviews || thumbnailRequests.wants(id) {
                    let source = slots[index].local ?? mounted[id]
                    do {
                        if let source { image = try await previews.store(id, data: nil, file: source) }
                        if image == nil, token == generation, let photo = live[id],
                           cachingPreviews || thumbnailRequests.wants(id),
                           let bitmap = await browser.thumbnail(photo), token == generation {
                            image = try await previews.store(id, image: bitmap)
                        }
                    } catch { notice?("Cannot cache device preview. " + error.localizedDescription) }
                }
                guard token == generation, indices[id] != nil || thumbnailRequests.inCarousel(id), let image else { continue }
                let cost = image.representations.first.map { $0.pixelsWide * $0.pixelsHigh * 4 } ?? 0
                thumbnails.setObject(image, forKey: id as NSUUID, cost: cost)
                if thumbnailRequests.inCarousel(id) { carouselPreviews[id] = image }
                thumbnailReady.send(id)
                if selected.contains(id) || thumbnailRequests.inCarousel(id) { thumbnailChanged?(id) }
            }
        }
    }
}
