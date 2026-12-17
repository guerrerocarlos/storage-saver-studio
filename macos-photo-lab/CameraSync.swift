import AppKit
import ImageCaptureCore
import Combine

/// One camera session and one serial copy loop. The slots belong only to
/// the device view. The editing library receives ordinary verified URLs.
final class CameraSync: ObservableObject {
    struct Slot: Identifiable {
        let id = UUID()
        let photo: CameraPhoto
        let capture: CameraReceipts.Capture
        var local: URL?
    }

    let browser = CameraBrowser()
    private let receipts = CameraReceipts()
    private var generation = UUID()
    private var order = CameraCopyOrder([])
    private var running = false
    private var catalogReady = false
    private(set) var slots: [Slot] = []
    private(set) var indices: [UUID: Int] = [:]
    private(set) var camera: ICCameraDevice?
    @Published private(set) var completed = 0
    @Published private(set) var paused = false
    @Published private(set) var transferring = false
    @Published private(set) var error: String?
    var pending: Bool { camera != nil && (!catalogReady || completed < slots.count) }

    var register: (([URL]) async -> Void)?
    var changed: (() -> Void)?
    var disconnected: (() -> Void)?
    var notice: ((String) -> Void)?

    func discover() {
        browser.onCatalog = { [weak self] camera, photos in self?.catalog(camera, photos) }
        browser.onDisconnect = { [weak self] in
            guard let self, self.camera != nil else { return }
            self.reset()
            self.disconnected?()
        }
        browser.discover()
    }

    func open(_ device: ICCameraDevice) {
        if camera === device { return }
        reset()
        camera = device
        browser.select(device)
    }

    func reset() {
        generation = UUID()
        thumbnailTask?.cancel()
        thumbnailTask = nil
        thumbnailRequests = CameraThumbnailRequests()
        camera = nil
        catalogReady = false
        slots = []
        indices = [:]
        order = CameraCopyOrder([])
        completed = 0
        error = nil
        paused = false
        thumbnails.removeAllObjects()
        browser.stop()
    }

    private func catalog(_ device: ICCameraDevice, _ photos: [CameraPhoto]) {
        guard device === camera, !catalogReady else { return }
        catalogReady = true
        let deviceID = device.uuidString ?? ""
        let catalog = photos.map { photo in
            Slot(photo: photo, capture: .init(device: deviceID, folder: photo.file.parentFolder?.name ?? "",
                name: photo.name, bytes: photo.bytes, date: photo.date))
        }
        let token = generation
        Task { @MainActor in
            let found = await receipts.existing(catalog.map(\.capture))
            guard token == generation else { return }
            if !found.isEmpty { await register?(found.keys.sorted().compactMap { found[$0] }) }
            guard token == generation else { return }
            // Expose the grid and the priority queue together, after verifying
            // local copies. A click on the first frame must not get lost.
            slots = catalog
            indices = Dictionary(uniqueKeysWithValues: slots.enumerated().map { ($1.id, $0) })
            for (index, url) in found { slots[index].local = url }
            completed = found.count
            order = CameraCopyOrder(slots.indices.filter { slots[$0].local == nil })
            changed?()
            run()
        }
    }

    func prioritize(_ id: UUID) {
        guard let index = indices[id] else { return }
        order.prioritize(index)
        if paused { resume() }
    }

    func pause() { paused = true }
    func resume() { paused = false; error = nil; run() }

    private func run() {
        guard !running, !paused, order.count > 0 else { return }
        running = true
        let token = generation
        Task { @MainActor in
            defer {
                running = false
                transferring = false
                if token != generation { run() }
            }
            while generation == token, !paused, let index = order.next() {
                let slot = slots[index]
                transferring = true
                do {
                    let url = try await slot.photo.copy(to: CameraImport.destination)
                    do { try await receipts.record(slot.capture, url: url) }
                    catch { notice?("Copy saved. Could not record camera history. " + error.localizedDescription) }
                    // A completed copy is still local if the user switched views.
                    await register?([url])
                    guard token == generation else { return }
                    slots[index].local = url
                    completed += 1
                    changed?()
                } catch {
                    guard token == generation else { return }
                    order.retry(index)
                    paused = true
                    self.error = "Couldn’t copy " + slot.photo.name + ". " + error.localizedDescription
                    notice?(self.error!)
                }
            }
        }
    }

    private let thumbnails: NSCache<NSUUID, NSImage> = {
        let cache = NSCache<NSUUID, NSImage>()
        cache.countLimit = 96
        return cache
    }()
    private var thumbnailTask: Task<Void, Never>?
    var thumbnailChanged: ((UUID) -> Void)?

    func thumbnail(_ id: UUID) -> NSImage? { thumbnails.object(forKey: id as NSUUID) }

    let thumbnailReady = PassthroughSubject<UUID, Never>()
    private var thumbnailRequests = CameraThumbnailRequests()

    func requestThumbnails(_ ids: [UUID]) {
        thumbnailRequests.setCarousel(ids)
        loadThumbnails()
    }

    func requestGridThumbnails(_ ids: [UUID]) {
        thumbnailRequests.setGrid(ids)
        loadThumbnails()
    }

    private func loadThumbnails() {
        guard thumbnailTask == nil, !thumbnailRequests.isEmpty else { return }
        let token = generation
        thumbnailTask = Task { @MainActor in
            defer { if token == generation { thumbnailTask = nil } }
            while token == generation, let id = thumbnailRequests.next() {
                guard let index = indices[id], slots[index].local == nil, thumbnail(id) == nil else { continue }
                let file = slots[index].photo.file
                guard let data = try? await file.requestThumbnailData(options: nil),
                      token == generation, let image = NSImage(data: data) else { continue }
                thumbnails.setObject(image, forKey: id as NSUUID)
                thumbnailReady.send(id)
                thumbnailChanged?(id)
            }
        }
    }
}
