import SwiftUI
import ImageCaptureCore

enum CameraImport {
    static let destination = URL.picturesDirectory.appending(path: "Storage Saver Studio/Camera Imports", directoryHint: .isDirectory)

    static func accepts(_ name: String) -> Bool {
        !name.hasPrefix(".") && !name.contains("/") && !name.contains("\\") &&
        !name.contains(":") && !name.contains("\0") &&
        PhotoSource.isPhoto(URL(fileURLWithPath: "/" + name))
    }

    // PTP objects have no filesystem path. Keep partial downloads out of the
    // filmstrip and publish on the same volume only after checking the size.
    static func copy(name: String, bytes: Int64, to folder: URL,
                     createDestination: Bool = true, download: (URL) async throws -> String) async throws -> URL {
        guard accepts(name), bytes > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let fm = FileManager.default
        if createDestination { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let staging = folder.appendingPathComponent(".sss-import-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let saved = try await download(staging)
        try Task.checkCancellation()
        guard saved == name else { throw CocoaError(.fileReadInvalidFileName) }
        let source = staging.appendingPathComponent(name)
        let values = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, values.fileSize == Int(bytes) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let original = folder.appendingPathComponent(name)
        var target = original
        var suffix = 1
        while fm.fileExists(atPath: target.path) {
            try Task.checkCancellation()
            // Reopening the same capture should restore its existing edits.
            if let existing = try? target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
               existing.isRegularFile == true, existing.isSymbolicLink != true, existing.fileSize == Int(bytes),
               fm.contentsEqual(atPath: source.path, andPath: target.path) { return target }
            suffix += 1
            target = folder.appendingPathComponent(original.deletingPathExtension().lastPathComponent + "-\(suffix)")
                .appendingPathExtension(original.pathExtension)
        }
        try Task.checkCancellation()
        try fm.moveItem(at: source, to: target)
        return target
    }
}

struct CameraPhoto: Identifiable {
    let file: ICCameraFile
    private let afc: CameraAFC?
    let name: String
    let date: Date?
    let bytes: Int64
    let format: String
    let parent: String
    var id: ObjectIdentifier { ObjectIdentifier(file) }

    init?(_ item: ICCameraItem, afc: CameraAFC?) {
        guard let file = item as? ICCameraFile, let name = file.name,
              CameraImport.accepts(name), file.fileSize > 0 else { return nil }
        self.file = file
        self.afc = afc
        self.name = name
        parent = file.parentFolder?.name ?? ""
        date = file.fileCreationDate ?? file.fileModificationDate
        bytes = file.fileSize
        format = (name as NSString).pathExtension.uppercased()
    }

    func download(to staging: URL, complete: @escaping DeviceDownload.Completion) -> Progress? {
        if let afc {
            return afc.download(name, parent: parent, size: bytes, to: staging,
                                fallback: { downloadPTP(to: staging, complete: $0) }, complete: complete)
        }
        return downloadPTP(to: staging, complete: complete)
    }

    private func downloadPTP(to staging: URL, complete: @escaping DeviceDownload.Completion) -> Progress? {
        let options: [ICDownloadOption: Any] = [
            .downloadsDirectoryURL: staging, .saveAsFilename: name,
            .deleteAfterSuccessfulDownload: false, .overwrite: false, .sidecarFiles: false
        ]
        return file.requestDownload(options: options) { saved, error in
            if let error { complete(.failure(error)) }
            else if let saved { complete(.success(saved)) }
            else { complete(.failure(CocoaError(.fileReadUnknown))) }
        }
    }

    func copy(to folder: URL) async throws -> URL {
        try await CameraImport.copy(name: name, bytes: bytes, to: folder) { staging in
            try await DeviceDownload.run(timeout: .seconds(60)) { complete in download(to: staging, complete: complete) }
        }
    }
}

enum CameraScanStage: Equatable {
    case reading, preparing, locked

    func title(percent: Int) -> String {
        switch self {
        case .reading:
            // Some devices only report 0 and 100. Wait for the ready
            // callback before changing stages, even if the counter hits 100.
            return (1..<100).contains(percent) ? "Reading photo list… \(percent)%" : "Reading photo list…"
        case .preparing: return "Preparing photos…"
        case .locked: return "Unlock the device and trust this Mac to see photos."
        }
    }
}

struct CameraScanNotice: View {
    let stage: CameraScanStage
    let camera: ICCameraDevice?
    var compact = false

    var body: some View {
        if stage == .locked {
            Label(stage.title(percent: 0), systemImage: "lock")
        } else {
            let hint = "Large libraries can take a while. Keep your device connected."
            if compact {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    title
                    Text(hint).foregroundStyle(.secondary).lineLimit(1)
                }.font(.callout)
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                    title.font(.headline)
                    Text(hint).foregroundStyle(.secondary)
                }.multilineTextAlignment(.center)
            }
        }
    }

    @ViewBuilder private var title: some View {
        if stage == .reading, let camera {
            // Keep progress updates local to the label, outside the grid's
            // observation path. There is no need to enumerate mediaFiles here.
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                Text(stage.title(percent: Int(camera.contentCatalogPercentCompleted))).monospacedDigit()
            }.fixedSize()
        } else {
            Text(stage.title(percent: 0))
        }
    }
}

// Start USB discovery on first use and reuse the browser across sheets.
// Recreating it can lose device notifications from icdd. Only keep a camera
// session open for the active source or importer. Delegate events run on main.
final class CameraBrowser: NSObject, ObservableObject, ICDeviceBrowserDelegate, ICCameraDeviceDelegate {
    private let browser = ICDeviceBrowser()
    @Published private(set) var cameras: [ICCameraDevice] = []
    @Published private(set) var active: ICCameraDevice?
    @Published private(set) var photos: [CameraPhoto] = []
    @Published private(set) var status = "Looking for a USB camera…"
    @Published private(set) var scanStage: CameraScanStage?
    var onCatalog: ((ICCameraDevice, [CameraPhoto]) -> Void)?
    private var thumbnailRequest: (item: ICCameraItem, token: UUID, completion: CheckedContinuation<CGImage?, Never>)?
    private var thumbnailTimeout: Task<Void, Never>?
    var onDisconnect: (() -> Void)?
    var onConnect: ((ICCameraDevice) -> Void)?
    private var presented = false
    private var closing = Set<ObjectIdentifier>()
    private var ready = false
    private var catalogTask: Task<Void, Never>?
    private var afc: CameraAFC?
    private var connectionID = UUID()
    @Published private(set) var lastTransport: String?

    private func clearAFC() {
        connectionID = UUID()
        afc?.invalidate()
        afc = nil
        lastTransport = nil
    }

    func start() {
        presented = true
        status = "Looking for a USB camera…"
        discover()
        if let camera = cameras.first { select(camera) }
    }

    func discover() {
        guard !browser.isBrowsing else { return }
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue:
            ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
        browser.start()
    }

    func stop() {
        presented = false
        select(nil)
    }

    func select(_ camera: ICCameraDevice?) {
        catalogTask?.cancel()
        clearAFC()
        finishThumbnail(nil)
        ready = false
        photos = []
        let previous = active
        active = camera
        scanStage = camera.map { $0.isAccessRestrictedAppleDevice ? .locked : .reading }
        if let previous, previous.hasOpenSession, closing.insert(ObjectIdentifier(previous)).inserted {
            previous.requestCloseSession()
        }
        guard let camera else { status = "Camera disconnected."; return }
        status = ""
        if !closing.contains(ObjectIdentifier(camera)) {
            camera.delegate = self
            camera.requestOpenSession()
        }
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        guard let camera = device as? ICCameraDevice,
              camera.transportType == ICDeviceTransport.transportTypeUSB.rawValue else { return }
        cameras.append(camera)
        if presented && active == nil { select(camera) }
        else if !presented { onConnect?(camera) }
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        didRemove(device)
    }

    func didRemove(_ device: ICDevice) {
        cameras.removeAll { $0 === device }
        closing.remove(ObjectIdentifier(device))
        device.delegate = nil
        if active === device {
            active = nil
            select(presented ? cameras.first : nil)
            onDisconnect?()
        }
    }

    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        guard device === active else {
            if error == nil { device.requestCloseSession() }
            return
        }
        if let error { scanStage = nil; status = error.localizedDescription; onDisconnect?() }
    }

    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {
        let requested = closing.remove(ObjectIdentifier(device)) != nil
        guard device === active else { device.delegate = nil; return }
        if requested && error == nil {
            device.requestOpenSession()
            return
        }
        catalogTask?.cancel()
        clearAFC()
        finishThumbnail(nil)
        ready = false
        photos = []
        scanStage = nil
        status = error?.localizedDescription ?? "Camera session closed."
        onDisconnect?()
    }

    func deviceDidBecomeReady(withCompleteContentCatalog camera: ICCameraDevice) {
        guard camera === active else { return }
        ready = true
        refresh(camera, immediate: true)
    }

    private func refresh(_ camera: ICCameraDevice, immediate: Bool = false) {
        guard camera === active, ready else { return }
        catalogTask?.cancel()
        if camera.isAccessRestrictedAppleDevice {
            scanStage = .locked
            return
        }
        if scanStage != nil { scanStage = .preparing }
        // ImageCaptureCore can report many changes in quick succession.
        catalogTask = Task { @MainActor [weak self] in
            if !immediate { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled, self?.active === camera else { return }
            guard let self else { return }
            if self.afc == nil {
                let token = self.connectionID
                self.afc = CameraAFC.session(for: camera) { [weak self] direct in
                    DispatchQueue.main.async { [weak self] in
                        let label = direct ? "AFC" : "PTP"
                        guard let self, self.connectionID == token, self.lastTransport != label else { return }
                        self.lastTransport = label
                    }
                }
            }
            let afc = self.afc
            let items = camera.mediaFiles ?? []
            self.catalogTask = Task.detached(priority: .userInitiated) { [weak self] in
                var photos: [CameraPhoto] = []
                for item in items {
                    if Task.isCancelled { return }
                    if let photo = CameraPhoto(item, afc: afc) { photos.append(photo) }
                }
                photos.sort {
                    if $0.date == $1.date { return $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                    return ($0.date ?? .distantPast) > ($1.date ?? .distantPast)
                }
                let sorted = photos
                await MainActor.run { [weak self] in
                    guard !Task.isCancelled, let self, self.active === camera else { return }
                    self.photos = sorted
                    self.scanStage = nil
                    self.status = sorted.isEmpty ? "No supported photos on this camera." : ""
                    self.onCatalog?(camera, sorted)
                }
            }
        }
    }

    // The grid already has one worker. List rows in the manual importer can
    // start together, so serialize their requests and skip recycled rows.
    private var thumbnailBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    @MainActor func thumbnail(_ photo: CameraPhoto) async -> CGImage? {
        if thumbnailBusy {
            await withCheckedContinuation { waiters.append($0) }
        }
        thumbnailBusy = true
        defer {
            if waiters.isEmpty { thumbnailBusy = false }
            else { waiters.removeFirst().resume() }
        }
        let file = photo.file
        guard !Task.isCancelled, let camera = active, file.device === camera else { return nil }
        defer { file.flushThumbnailCache() }
        if let image = await request(file, delegate: false) { return image }
        guard !Task.isCancelled, active === camera else { return nil }
        return await request(file, delegate: true)
    }

    // Some cameras supply only a delegate thumbnail. A missing callback
    // must not strand the worker, and a late one cannot finish a newer item.
    @MainActor private func request(_ file: ICCameraFile, delegate: Bool) async -> CGImage? {
        let token = UUID()
        return await withCheckedContinuation { continuation in
            thumbnailRequest = (file, token, continuation)
            thumbnailTimeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                if self?.thumbnailRequest?.token == token { self?.finishThumbnail(nil) }
            }
            if delegate {
                file.requestThumbnail()
            } else {
                let receive: @MainActor @Sendable (Data?) async -> Void = { [weak self] data in
                    guard let self, self.thumbnailRequest?.token == token else { return }
                    let image = await Task.detached(priority: .utility) { data.flatMap(DevicePreviews.decode) }.value
                    if self.thumbnailRequest?.token == token { self.finishThumbnail(image) }
                }
                file.requestThumbnailData(options: nil) { data, _ in
                    Task { await receive(data) }
                }
            }
        }
    }

    private func finishThumbnail(_ image: CGImage?) {
        thumbnailTimeout?.cancel()
        thumbnailTimeout = nil
        let request = thumbnailRequest
        thumbnailRequest = nil
        request?.completion.resume(returning: image)
    }

    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) { refresh(camera) }
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) { refresh(camera) }
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) { refresh(camera) }
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {
        guard camera === active, thumbnailRequest?.item === item else { item.flushThumbnailCache(); return }
        finishThumbnail(error == nil ? thumbnail : nil)
    }
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {
        guard let camera = active, device === camera else { return }
        scanStage = .reading
        refresh(camera)
    }
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {
        if device === active { clearAFC(); scanStage = .locked }
    }
}

private struct CameraPhotoRow: View {
    let browser: CameraBrowser
    let photo: CameraPhoto
    @State private var image: NSImage?

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                if let image { Image(nsImage: image).resizable().scaledToFit() }
                else { Image(systemName: "photo").foregroundStyle(.secondary) }
            }
            .frame(width: 96, height: 64)
            .task(id: photo.id) {
                try? await Task.sleep(for: .milliseconds(70))
                guard !Task.isCancelled, image == nil, let bitmap = await browser.thumbnail(photo), !Task.isCancelled else { return }
                image = NSImage(cgImage: bitmap, size: .zero)
            }
            .onDisappear { image = nil }
            Text(photo.name).lineLimit(1).truncationMode(.middle)
            Spacer()
            if let date = photo.date {
                Text(date, format: .dateTime.year().month().day().hour().minute()).foregroundStyle(.secondary)
            }
            Text(ByteCountFormatter.string(fromByteCount: photo.bytes, countStyle: .file))
                .monospacedDigit().frame(width: 88, alignment: .trailing)
        }
        .padding(.vertical, 3)
    }
}

struct CameraImportSheet: View {
    let finish: ([URL], String?) -> Void
    let sync: CameraSync
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var browser: CameraBrowser
    @State private var selection = Set<CameraPhoto.ID>()
    @State private var format = ""
    @State private var folder = CameraImport.destination
    @State private var progress: String?
    @State private var stopping = false

    private var visible: [CameraPhoto] {
        format.isEmpty ? browser.photos : browser.photos.filter { $0.format == format }
    }

    var body: some View {
        let rows = visible
        let chosen = rows.filter { selection.contains($0.id) }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Import from Camera", systemImage: "camera").font(.headline)
                if browser.cameras.count > 1 {
                    Menu(browser.active?.name ?? "Choose Camera") {
                        ForEach(browser.cameras, id: \.self) { camera in
                            Button(camera.name ?? "Camera") { browser.select(camera) }
                        }
                    }.frame(maxWidth: 180)
                } else if let name = browser.active?.name {
                    Text(name).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Format", selection: $format) {
                    Text("All photos (\(browser.photos.count))").tag("")
                    ForEach(Set(browser.photos.map(\.format)).sorted(), id: \.self) { ext in
                        Text(ext).tag(ext)
                    }
                }.labelsHidden().frame(width: 156)
                Button("Select All") { selection = Set(rows.map(\.id)) }.disabled(rows.isEmpty)
            }.disabled(progress != nil)
            List(rows, selection: $selection) { photo in
                CameraPhotoRow(browser: browser, photo: photo)
            }
            .disabled(progress != nil)
            .overlay {
                if rows.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "camera").font(.largeTitle)
                        if let stage = browser.scanStage {
                            CameraScanNotice(stage: stage, camera: browser.active)
                        } else {
                            Text(browser.status).font(.headline)
                        }
                        if browser.active == nil {
                            Text("Connect and turn on your camera. On Fujifilm, choose USB CARD READER.")
                            Text("If prompted, allow access to removable volumes in Privacy & Security → Files & Folders.")
                        } else {
                            Button("Retry") { browser.select(browser.active) }
                        }
                    }.multilineTextAlignment(.center).foregroundStyle(.secondary)
                }
            }
            HStack {
                Label("Copy to", systemImage: "folder")
                Text((folder.path as NSString).abbreviatingWithTildeInPath)
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(folder.path)
                Spacer()
                Button("Choose…") { chooseFolder() }.disabled(progress != nil)
            }
            Divider()
            HStack {
                if let progress {
                    ProgressView().controlSize(.small)
                    Text(progress).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(stopping ? "Stopping…" : "Stop After This Photo") { stopping = true }
                        .disabled(stopping)
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        if chosen.isEmpty {
                            Text("Use ⌘-click or Shift-click to select multiple photos.")
                        } else {
                            let bytes = chosen.reduce(Int64(0)) { $0 + $1.bytes }
                            Text("\(chosen.count) selected · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
                        }
                        Text("Originals stay on the camera.").foregroundStyle(.secondary)
                    }.font(.callout)
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Import Selected") { Task { await transfer(chosen) } }
                        .keyboardShortcut(.defaultAction).disabled(chosen.isEmpty)
                }
            }.frame(height: 38)
        }
        .padding(20).frame(width: 720, height: 550)
        .interactiveDismissDisabled(progress != nil)
        .onChange(of: format) { selection.removeAll() }
        .onChange(of: browser.active) { format = ""; selection.removeAll() }
        .onChange(of: browser.photos.map(\.id)) {
            if !format.isEmpty && visible.isEmpty { format = "" }
            selection.formIntersection(browser.photos.map(\.id))
        }
        .onAppear { browser.start() }
        .onDisappear { browser.stop() }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Copy Camera Originals"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { folder = url }
    }

    @MainActor private func transfer(_ photos: [CameraPhoto]) async {
        guard progress == nil, let camera = browser.active else { return }
        var urls: [URL] = []
        var failure: String?
        for photo in photos {
            if stopping { break }
            guard camera === browser.active, camera.hasOpenSession else {
                failure = "Camera disconnected."
                break
            }
            progress = "Copying \(urls.count + 1) of \(photos.count) · \(photo.name)"
            do {
                let capture = photo.capture(device: camera.studioID)
                let url = try await photo.copy(to: folder)
                urls.append(url)
                await sync.record(capture, url: url, name: camera.name)
            }
            catch {
                failure = "Couldn’t copy \(photo.name). \(error.localizedDescription)"
                break
            }
        }
        dismiss()
        finish(urls, failure)
    }
}
