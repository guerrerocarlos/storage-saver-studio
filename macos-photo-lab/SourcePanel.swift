import SwiftUI
import ImageCaptureCore

extension Model {
    func chooseFolders(at root: URL? = nil) {
        let panel = NSOpenPanel()
        panel.title = "Add Photo Folders"
        panel.prompt = "Add"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.directoryURL = root
        if panel.runModal() == .OK { addFolders(panel.urls) }
    }
}

// Keep drive shortcuts local to this window. The regular window drop delegate
// handles file URLs from Finder and opens them immediately.
final class FolderShortcutDrag: ObservableObject {
    var sidebar = CGRect.zero
    var folders = CGRect.zero
    @Published var pointer: (url: URL, point: CGPoint)?

    var target: CGRect {
        guard !folders.isEmpty else { return .zero }
        let top = max(sidebar.minY, folders.minY)
        return CGRect(x: sidebar.minX, y: top, width: sidebar.width, height: max(0, sidebar.maxY - top))
    }
}

struct FolderDragFeedback: View {
    @ObservedObject var drag: FolderShortcutDrag
    var body: some View {
        if let pointer = drag.pointer {
            GeometryReader { geo in
                let origin = geo.frame(in: .global).origin
                let rect = drag.target
                let inside = rect.contains(pointer.point)
                if inside {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary, lineWidth: 2)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX - origin.x, y: rect.midY - origin.y)
                }
                Label(pointer.url.lastPathComponent, systemImage: inside ? "folder.badge.plus" : "folder.fill")
                    .lineLimit(1).padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                    .offset(x: pointer.point.x - origin.x + 10, y: pointer.point.y - origin.y + 10)
            }
        }
    }
}

struct SourcePanel: View {
    @ObservedObject var model: Model
    @ObservedObject var browser: CameraBrowser
    @ObservedObject var sync: CameraSync
    @State private var volumes: [URL] = []
    private struct Removal {
        let name: String
        let action: @MainActor () async -> Void
    }
    @State private var removal: Removal?
    @State private var ejectingVolume: URL?
    @State private var ejectFailure: String?
    private var visibleVolumes: [URL] { volumes.filter { !sync.hiddenVolumes.contains($0) } }
    private var visibleCameras: [ICCameraDevice] {
        browser.cameras.filter { !sync.hiddenCameras.contains($0.studioID) }
    }

    private func removeButton(_ name: String, action: @escaping @MainActor () async -> Void) -> some View {
        Button("Remove Device…", role: .destructive) { removal = Removal(name: name, action: action) }
            .disabled(!sync.ready || model.cropEditing || model.imageFullscreen)
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.caption.weight(.semibold)).tracking(0.7)
            .foregroundStyle(UITheme.color("text.secondary")).padding(.leading, 9).padding(.top, 12)
    }

    private func row(_ title: String, icon: String, selected: Bool, offline: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).frame(width: 17)
                Text(title).lineLimit(1).truncationMode(.middle)
                if offline { Text("Offline").font(.caption).foregroundStyle(.secondary).fixedSize() }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9).frame(height: 30)
            .background(UITheme.color("overlay.ink").opacity(selected ? 0.15 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).focusEffectDisabled().opacity(offline ? 0.5 : 1)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func isOffline(_ folder: URL) -> Bool {
        guard folder.path.hasPrefix("/Volumes/") else { return false }
        return !volumes.contains { folder.path == $0.path || folder.path.hasPrefix($0.path + "/") }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                heading("LIBRARY")
                row("All Photos", icon: "photo.stack", selected: model.collection == .all) { model.showCollection(.all) }
                heading("DEVICES")
                ForEach(visibleCameras, id: \.self) { device in
                    cameraRow(id: device.studioID, name: device.name ?? "USB Camera", connected: true)
                }
                ForEach(offlineCameras) { saved in
                    cameraRow(id: saved.id, name: saved.name, connected: false)
                }
                ForEach(visibleVolumes, id: \.self) { volume in
                    HStack(spacing: 0) {
                        row(volume.lastPathComponent, icon: "externaldrive", selected: model.collection.driveRoot == volume) {
                            model.browseDrive(volume)
                        }.help("Browse " + volume.path)
                        Button { eject(volume) } label: {
                            if ejectingVolume == volume {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "eject.fill").font(.system(size: 12))
                                    .frame(width: 26, height: 26).contentShape(Rectangle())
                            }
                        }.buttonStyle(.plain).focusEffectDisabled()
                            .help("Eject " + volume.lastPathComponent)
                            .accessibilityLabel("Eject " + volume.lastPathComponent)
                            .disabled(!canEject(volume))
                    }
                    .contextMenu {
                        Button("Eject", systemImage: "eject") { eject(volume) }.disabled(!canEject(volume))
                        removeButton(volume.lastPathComponent) { await sync.removeVolume(volume) }
                    }
                }
                if visibleVolumes.isEmpty && visibleCameras.isEmpty && offlineCameras.isEmpty {
                    Text("No devices connected").font(.caption).foregroundStyle(.secondary).padding(9)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        heading("FOLDERS")
                        Spacer()
                        Button { model.chooseFolders() } label: {
                            Image(systemName: "plus").frame(width: 26, height: 22)
                        }.buttonStyle(.plain).padding(.top, 10).help("Add folders").accessibilityLabel("Add folders")
                    }
                    ForEach(model.folders) { folder in
                        let offline = isOffline(folder.url)
                        row(folder.url.lastPathComponent, icon: folder.importSelected == true ? "folder.badge.plus" : "folder",
                            selected: model.collection == .folder(folder.url) ||
                                (model.collection == .camera && sync.active?.folder == folder.url), offline: offline) {
                            model.showCollection(.folder(folder.url))
                        }.help(folder.url.path).contextMenu {
                            Toggle("Import Selected", isOn: Binding(get: { folder.importSelected == true },
                                set: { model.setImportSelected($0, for: folder.url) })).disabled(!sync.ready || offline)
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder.url]) }.disabled(offline)
                            Button("Remove from Sidebar") {
                                let key = DeviceCatalog.key(for: folder.url)
                                if sync.catalogs[key] != nil {
                                    removal = Removal(name: folder.url.lastPathComponent) {
                                        model.removeFolder(folder.url)
                                        await sync.removeDevices([key])
                                    }
                                } else { model.removeFolder(folder.url) }
                            }
                        }
                        if sync.active?.folder == folder.url { importStatus }
                    }
                    if model.folders.isEmpty {
                        Text("Drop folders here to browse photos in place.")
                            .font(.callout).foregroundStyle(.secondary).padding(9)
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                    model.shortcutDrag.folders = $0
                }
            }.padding(.horizontal, 9).padding(.bottom, 16)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            model.shortcutDrag.sidebar = $0
        }
        .onDisappear { model.shortcutDrag.sidebar = .zero }
        .background(UITheme.color("window.chrome"))
        .alert("Remove “\(removal?.name ?? "")” from the sidebar?",
               isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
               presenting: removal) { target in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) {
                Task { @MainActor in await target.action() }
            }
        } message: { _ in
            Text("Studio will delete cached previews for this source and stop queued imports. Originals, imported copies and edits will be kept.")
        }
        .alert("Couldn’t eject drive", isPresented: Binding(get: { ejectFailure != nil },
            set: { if !$0 { ejectFailure = nil } }), presenting: ejectFailure) { _ in
            Button("OK", role: .cancel) {}
        } message: { Text($0) }
        .onAppear { refreshVolumes() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in refreshVolumes() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in refreshVolumes() }
    }

    private func canEject(_ volume: URL) -> Bool {
        guard ejectingVolume == nil, !sync.deviceCopy.uses(volume), !model.exporting, !model.cropEditing else { return false }
        if let folder = sync.active?.folder, folder.path == volume.path || folder.path.hasPrefix(volume.path + "/") {
            return !sync.transferring && (!sync.pending || sync.paused)
        }
        return true
    }

    private func eject(_ volume: URL) {
        guard canEject(volume) else { return }
        ejectingVolume = volume
        Task { @MainActor in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try NSWorkspace.shared.unmountAndEjectDevice(at: volume)
                }.value
                refreshVolumes()
            } catch { ejectFailure = volume.lastPathComponent + " — " + error.localizedDescription }
            ejectingVolume = nil
        }
    }

    private var offlineCameras: [DeviceCatalog] {
        let connected = Set(browser.cameras.map(\.studioID))
        return sync.catalogs.values.filter { $0.folder == nil && !connected.contains($0.id) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @ViewBuilder private func cameraRow(id: String, name: String, connected: Bool) -> some View {
        row(name, icon: "camera",
            selected: model.collection == .camera && sync.activeID == id, offline: !connected) {
            model.openCamera(id)
        }.disabled(!sync.ready)
        .help(connected ? "Browse photos and import only selected originals" : "Offline · Browse cached previews and local copies")
        .contextMenu {
            removeButton(name) { await sync.removeDevices([id]) }
        }
        if sync.activeID == id { importStatus }
    }

    @ViewBuilder private var importStatus: some View {
        if sync.pending {
            HStack {
                let chosen = sync.selectedSlots
                let local = chosen.filter { $0.local != nil }.count
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(local) of \(chosen.count) selected local").font(.caption.monospacedDigit())
                    ProgressView(value: Double(local), total: Double(max(1, chosen.count))).controlSize(.small)
                }
                Button { if sync.paused { sync.resume() } else { sync.pause() } } label: {
                    Image(systemName: sync.paused ? "play.fill" : "pause.fill").frame(width: 22, height: 26)
                }.buttonStyle(.plain).help(sync.paused ? "Resume import" : "Pause after this photo")
                    .accessibilityLabel(sync.paused ? "Resume import" : "Pause import")
            }.padding(.horizontal, 10).padding(.bottom, 6)
        }
        if sync.cachingPreviews {
            Text("Caching previews…").font(.caption).foregroundStyle(.secondary).padding(.leading, 34)
        }
        if let error = sync.error {
            Text(error).font(.caption).padding(.horizontal, 10).textSelection(.enabled)
        }
    }

    private func refreshVolumes() {
        Task {
            volumes = await Task.detached(priority: .utility) {
                let mounts = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsInternalKey],
                    options: [.skipHiddenVolumes]) ?? []
                return mounts.filter { $0.path.hasPrefix("/Volumes/") &&
                    (try? $0.resourceValues(forKeys: [.volumeIsInternalKey]).volumeIsInternal) != true }
            }.value
        }
    }
}

// Serialize grid decode so a fast scroll cannot start many simultaneous RAW developments.
actor FolderThumbnails {
    static let shared = FolderThumbnails()
    private static let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()

    static func cached(_ url: URL) -> NSImage? { cache.object(forKey: url as NSURL) }

    func load(_ url: URL) -> NSImage? {
        guard !Task.isCancelled else { return nil }
        if let cached = Self.cached(url) { return cached }
        guard let options = AdvancedSettings.defaults.dictionary["raw_options"] as? [String: Any],
              let bitmap = try? NativePipeline.thumbnailBitmap(url, options: options) else { return nil }
        let image = NSImage(cgImage: bitmap, size: NSSize(width: bitmap.width, height: bitmap.height))
        Self.cache.setObject(image, forKey: url as NSURL, cost: bitmap.bytesPerRow * bitmap.height)
        return image
    }
}

private struct DeviceCopyBar: View {
    @ObservedObject var copy: DeviceCopy
    let sync: CameraSync
    let source: DeviceCopy.Source
    let enabled: Bool
    @State private var details = false

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.title = "Copy All Photos"
        panel.prompt = "Copy To"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if case .disk(let root) = source {
            panel.message = "Copy all photos in " + root.lastPathComponent + " and its subfolders. Originals stay in place."
        } else {
            panel.message = "Copy all photos on the device, including unselected photos. Originals stay on the device."
        }
        if panel.runModal() == .OK, let destination = panel.url {
            sync.copyAll(source, to: destination)
        }
    }

    private var status: String {
        let progress = "\(copy.copied)/\(copy.total) · \(copy.percent)%"
        if copy.running {
            if !copy.message.isEmpty { return copy.message }
            return (copy.retrying ? "Retrying " : "Copying ") + progress
        }
        if copy.total == 0 { return copy.issues.isEmpty ? copy.message : "Copy issues" }
        return progress + (copy.issues.isEmpty ? "" : " · \(copy.issues.count) issues")
    }

    var body: some View {
        HStack(spacing: 6) {
            if copy.source == source || copy.running {
                Button { details.toggle() } label: {
                    HStack(spacing: 5) {
                        if copy.running { ProgressView().controlSize(.small) }
                        else if !copy.issues.isEmpty || copy.copied < copy.total { Image(systemName: "exclamationmark.triangle") }
                        Text(status).font(.caption.monospacedDigit()).lineLimit(1)
                    }
                }.buttonStyle(.plain).help("Copy details and destination")
                .popover(isPresented: $details) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(copy.running ? "Copying originals" : copy.message).font(.headline)
                        Text("\(copy.copied) of \(copy.total) verified · \(copy.percent)%").monospacedDigit()
                        if let destination = copy.destination {
                            Text(destination.path).font(.caption).textSelection(.enabled)
                            Button("Show in Finder") { NSWorkspace.shared.open(destination) }
                        }
                        if !copy.issues.isEmpty {
                            Divider()
                            Text("Copy issues (\(copy.issues.count))").font(.headline)
                            ScrollView {
                                Text(copy.issues.joined(separator: "\n")).font(.caption).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.frame(maxHeight: 180)
                        }
                    }.padding().frame(width: 330)
                }
            }
            if copy.running {
                Button { copy.stop() } label: { Image(systemName: "stop.circle") }
                    .buttonStyle(.plain).help("Stop copying and keep verified photos").accessibilityLabel("Stop copying")
            } else {
                Button("Copy To…", action: chooseDestination)
                    .disabled(!enabled)
                    .help("Copy all original photos to another folder or drive, independent of selection")
            }
        }
    }
}

/// Only the thin inner frame observes copy progress. Selection continues
/// to use the outer outline and checkmark.
private struct CopyBorder: View {
    @ObservedObject var copy: DeviceCopy
    let key: DeviceCopy.Key
    var body: some View {
        if copy.contains(key) {
            RoundedRectangle(cornerRadius: 3).strokeBorder(.white.opacity(0.58), lineWidth: 1.5)
                .allowsHitTesting(false).accessibilityLabel("Copied to destination")
        }
    }
}

private struct PhotoGridTile: View {
    let name: String
    let file: URL?
    var cameraPreview: NSImage? = nil
    var deviceManaged = false
    var copied: CopyBorder? = nil
    var offline = false
    var disposition:PhotoDisposition = .unmarked
    let selected: Bool
    let toggle: () -> Void
    @State private var thumbnail: NSImage?

    var body: some View {
        Button(action: toggle) {
            VStack(spacing: 6) {
                Rectangle().fill(UITheme.color("viewer.background")).aspectRatio(1.5, contentMode: .fit)
                    .overlay {
                        if let image = thumbnail ?? cameraPreview { Image(nsImage: image).resizable().scaledToFit().opacity(offline || disposition == .rejected ? 0.5 : 1) }
                        else { Image(systemName: "photo").foregroundStyle(.secondary) }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if disposition != .unmarked {
                            Image(systemName: disposition == .picked ? "heart.fill":"xmark")
                                .font(.system(size:14,weight:.bold)).foregroundStyle(.white).padding(6)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if file == nil {
                            Image(systemName: offline ? "cable.connector" : "arrow.triangle.2.circlepath").font(.caption.bold())
                                .padding(5).background(UITheme.color("viewer.background").opacity(0.8), in: Circle())
                                .padding(5)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill").font(.title3)
                                .background(UITheme.color("viewer.background"), in: Circle()).padding(6)
                        }
                    }
                    .overlay { copied }
                Text(name).font(.caption).lineLimit(1).truncationMode(.middle)
            }
            .padding(5)
            .background(UITheme.color(selected ? "filmstrip.selected" : "filmstrip.cell"), in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(UITheme.color("filmstrip.activeBorder"), lineWidth: selected ? 2 : 0) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusEffectDisabled().accessibilityLabel(name)
        .accessibilityValue(offline ? "Offline" : file == nil ? "On device" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task(id: file) {
            guard !deviceManaged, let file else { return }
            let image = await FolderThumbnails.shared.load(file)
            if !Task.isCancelled { thumbnail = image }
        }
        .onDisappear { thumbnail = nil }
    }
}

private struct CameraGridTile: View {
    let slot: CameraSync.Slot
    let sync: CameraSync
    let disposition:PhotoDisposition
    let selected: Bool
    let offline: Bool
    let toggle: () -> Void
    @State private var preview: NSImage?

    var body: some View {
        PhotoGridTile(name: slot.capture.name, file: slot.local, cameraPreview: preview, deviceManaged: true,
                      copied: CopyBorder(copy: sync.deviceCopy, key: sync.copyKey(slot)), offline: offline, disposition:disposition, selected: selected, toggle: toggle)
            .onAppear { preview = sync.thumbnail(slot.id) }
            .onReceive(sync.thumbnailReady) { id in
                if id == slot.id { preview = sync.thumbnail(id) }
            }
            .onDisappear { preview = nil }
    }
}

// Measure the laid-out tiles, including the label and padding, so drag endpoints
// stay aligned at every zoom level and after scrolling.
private struct GridFrames: PreferenceKey {
    static let defaultValue: [Int: Anchor<CGRect>] = [:]
    static func reduce(value: inout [Int: Anchor<CGRect>], nextValue: () -> [Int: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct GridPointerLayer: NSViewRepresentable {
    let frames: [Int: CGRect]
    let selected: (Int) -> Bool
    let click: (Int, Bool) -> Void
    let edit: (Int) -> Void
    let preview: (ClosedRange<Int>?) -> Void
    let commit: (PhotoGridDrag) -> Void

    func makeNSView(context: Context) -> PointerView { PointerView() }
    func updateNSView(_ view: PointerView, context: Context) { view.layerInput = self }
    static func dismantleNSView(_ view: PointerView, coordinator: ()) { view.reset() }

    final class PointerView: NSView {
        var layerInput: GridPointerLayer?
        private var origin = CGPoint.zero
        private var drag: PhotoGridDrag?
        private var dragging = false
        private var lastClick: Int?
        private var pendingClick: DispatchWorkItem?
        private var scrollTimer: Timer?
        private var lastEvent: NSEvent?
        override var isFlipped: Bool { true }

        private func index(at point: CGPoint) -> Int? {
            layerInput?.frames.first { $0.value.contains(point) }?.key
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            // Leave gaps, folder shortcuts, scrolling and magnification to SwiftUI.
            guard let parent = superview, index(at: convert(point, from: parent)) != nil else { return nil }
            return self
        }

        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            guard let index = index(at: point) else { return }
            if event.clickCount == 2, lastClick == index {
                pendingClick?.cancel()
                pendingClick = nil
                lastClick = nil
                layerInput?.edit(index)
                return
            }
            finishPendingClick()
            origin = point
            drag = PhotoGridDrag(start: index)
        }

        override func mouseDragged(with event: NSEvent) {
            guard drag != nil else { return }
            let point = convert(event.locationInWindow, from: nil)
            guard dragging || hypot(point.x - origin.x, point.y - origin.y) >= 4 else { return }
            lastEvent = event
            updateRange(point)
            if scrollTimer == nil {
                let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.scrollAtEdge() }
                }
                scrollTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        }

        private func scrollAtEdge() {
            guard let event = lastEvent, autoscroll(with: event) else { return }
            updateRange(convert(event.locationInWindow, from: nil))
        }

        private func updateRange(_ point: CGPoint) {
            guard var current = drag, let frames = layerInput?.frames else { return }
            // Gaps and the empty part of the last row snap to the nearest photo.
            func distance(_ rect: CGRect) -> CGFloat {
                hypot(rect.midX - point.x, rect.midY - point.y)
            }
            let nearest = frames.min { distance($0.value) < distance($1.value) }?.key
            guard let end = nearest, !dragging || end != current.end else { return }
            current.move(to: end)
            drag = current
            dragging = true
            layerInput?.preview(current.range)
        }

        override func mouseUp(with event: NSEvent) {
            guard let start = drag?.start, let input = layerInput else { return }
            let point = convert(event.locationInWindow, from: nil)
            if dragging {
                updateRange(point)
                input.preview(nil)
                if let drag { input.commit(drag) }
                lastClick = nil
            } else if index(at: point) == start {
                lastClick = start
                let shift = event.modifierFlags.contains(.shift)
                if input.selected(start) && !shift {
                    // An already selected original must not leave the queue on
                    // the first click of a double-click.
                    let work = DispatchWorkItem { [weak self] in
                        self?.pendingClick = nil
                        if self?.layerInput?.selected(start) == true { input.click(start, false) }
                    }
                    pendingClick = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
                } else { input.click(start, shift) }
            }
            endDrag()
        }

        private func finishPendingClick() {
            if let work = pendingClick {
                pendingClick = nil
                work.perform()
                work.cancel()
            }
        }

        private func endDrag() {
            scrollTimer?.invalidate()
            scrollTimer = nil
            lastEvent = nil
            drag = nil
            dragging = false
        }

        func reset() {
            endDrag()
            pendingClick?.cancel()
            pendingClick = nil
            layerInput = nil
        }
    }
}

private struct GridElement<Item, ID: Hashable>: Identifiable {
    let id: ID
    let index: Int
    let item: Item
}

private struct SourcePhotoGrid<Item, ID: Hashable & Sendable, Tile: View>: View {
    let items: [Item]
    let id: KeyPath<Item, ID>
    @Binding var zoom: FolderGridZoom
    let history: GridScrollHistory
    let source: GridScrollHistory.Source
    var visibilityChanged: (([ID]) -> Void)? = nil
    var keyboardTarget: ID?
    var firstPhoto = 0
    var isPhoto: (Item) -> Bool = { _ in true }
    let selected: (Item) -> Bool
    let toggle: (Item, Bool) -> Void
    let edit: (Item) -> Void
    let include: ([Item]) -> Void
    @ViewBuilder let tile: (Item, Bool, @escaping () -> Void) -> Tile
    @GestureState private var pinch: CGFloat = 1
    @State private var position = ScrollPosition(idType: ID.self)
    @State private var visibleIDs = Set<ID>()
    @State private var restored = false
    @State private var preview: ClosedRange<Int>?

    private func pointer(_ frames: [Int: CGRect]) -> some View {
        GridPointerLayer(frames: frames, selected: { i in
            items.indices.contains(i) && selected(items[i])
        }, click: { i, shift in
            if items.indices.contains(i) { toggle(items[i], shift) }
        }, edit: { i in
            if items.indices.contains(i) { edit(items[i]) }
        }, preview: { preview = $0 }, commit: { drag in
            guard items.indices.contains(drag.start), items.indices.contains(drag.end) else { return }
            let slice = items[drag.range]
            include(drag.start <= drag.end ? Array(slice) : Array(slice.reversed()))
        })
    }

    var body: some View {
        GeometryReader { viewport in
            let inset = FolderGridZoom.inset
            let layout = zoom.layout(available: viewport.size.width - 2 * inset, pinch: pinch)
            let column = GridItem(.fixed(layout.width), spacing: FolderGridZoom.spacing)
            let cells = items.indices.lazy.map { GridElement(id: items[$0][keyPath: id], index: $0, item: items[$0]) }
            ScrollView {
                LazyVGrid(columns: Array(repeating: column, count: layout.columns), spacing: FolderGridZoom.spacing) {
                    ForEach(cells) { cell in
                        tile(cell.item, selected(cell.item) || preview?.contains(cell.index) == true) {
                            toggle(cell.item, NSEvent.modifierFlags.contains(.shift))
                        }
                        .anchorPreference(key: GridFrames.self, value: .bounds) {
                            cell.index >= firstPhoto && isPhoto(cell.item) ? [cell.index: $0] : [:]
                        }
                    }
                }
                .scrollTargetLayout()
                .overlayPreferenceValue(GridFrames.self) { anchors in
                    GeometryReader { proxy in
                        pointer(anchors.mapValues { proxy[$0] })
                    }
                }
                .padding(inset)
            }
            .scrollPosition($position, anchor: .center)
            .onScrollGeometryChange(for: GridScrollHistory.Viewport?.self) { geometry in
                GridScrollHistory.Viewport(offset: geometry.contentOffset.y, contentHeight: geometry.contentSize.height,
                                           height: geometry.containerSize.height, count: items.count,
                                           columns: layout.columns, tileWidth: layout.width)
            } action: { _, view in
                // Folder scans can briefly leave the grid empty. Never let
                // that initial layout replace the position we came back for.
                guard let view else { restored = false; return }
                if !restored {
                    restored = true
                    if let y = history.restoredOffset(source, in: view, items: items, id: id) {
                        // Wait for the padded lazy grid to finish layout.
                        // Scrolling in this callback adds its top inset twice.
                        DispatchQueue.main.async {
                            if y == view.limit && y > 0 { position.scrollTo(edge: .bottom) }
                            else { position.scrollTo(y: y) }
                        }
                        return
                    }
                }
                history.remember(source, in: view, items: items, id: id)
            }
            .onScrollTargetVisibilityChange(idType: ID.self, threshold: 0.01) { ids in
                visibleIDs = Set(ids)
                visibilityChanged?(ids)
            }
            .onChange(of: keyboardTarget) { _, target in
                if let target, !visibleIDs.contains(target) { position.scrollTo(id: target, anchor: .center) }
            }
            .onDisappear { visibilityChanged?([]) }
            .simultaneousGesture(
                MagnifyGesture()
                    .updating($pinch) { value, scale, _ in scale = value.magnification }
                    .onEnded { zoom.magnify(by: $0.magnification) }
            )
        }
    }
}

struct SourceBrowserView: View {
    @ObservedObject var model: Model
    @ObservedObject var sync: CameraSync
    @ObservedObject var browser: CameraBrowser

    @ViewBuilder private func header(_ title: String, count: Int, total: Int, folder: URL?, importing: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
                    if importing, folder == nil, sync.camera != nil, let transport = browser.lastTransport {
                        Text(transport).font(.caption).foregroundStyle(.secondary)
                            .help("Last photo transfer used " + (transport == "AFC" ? "Apple File Conduit" : "Image Capture"))
                    }
                }
                if importing && sync.scanning && folder == nil {
                    if total > 0 {
                        CameraScanNotice(stage: browser.scanStage ?? .preparing, camera: browser.active, compact: true)
                    }
                } else {
                    Text("\(count) of \(total) selected · \(importing ? "Select to import" : "Click to toggle") · Drag or Shift-click a range · Double-click to edit")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if importing, let id = sync.activeID {
                DeviceCopyBar(copy: sync.deviceCopy, sync: sync,
                              source: folder.map(DeviceCopy.Source.disk) ?? .camera(id),
                              enabled: !sync.scanning && !sync.transferring && !sync.available.isEmpty &&
                                  (folder != nil || (sync.camera != nil && browser.scanStage == nil && !browser.photos.isEmpty)))
            }
            if let folder {
                FlatSwitch(title: "Import Selected", isOn: Binding(get: { importing },
                    set: { model.setImportSelected($0, for: folder) }), showsTitle: true)
                    .disabled(!sync.ready)
                    .help("Copy selected originals to this Mac for offline editing. Turn off to work in place.")
            }
            Button("Select All") { model.selectGrid(true) }.disabled(total == 0 || (importing && sync.scanning))
            Button("Clear") { model.selectGrid(false) }.disabled(count == 0)
            Button("Edit Selected") {
                if let id = model.collectionIDs.first { model.openCarouselItem(id) }
            }.disabled(count == 0 || model.collectionIDs.isEmpty)
        }.padding(14)
        Divider()
    }

    private var allPhotos: some View {
        let files = model.libraryGrid
        return VStack(alignment: .leading, spacing: 0) {
            header("All Photos", count: model.temporarySelection.count, total: files.count, folder: nil, importing: false)
            SourcePhotoGrid(items: model.scanningFolder ? [] : model.folders.map(\.url) + files,
                            id: \.self, zoom: $model.gridZoom, history: model.gridScroll, source: .all, keyboardTarget: model.gridKeyboardTarget,
                            firstPhoto: model.folders.count, selected: model.temporarySelection.contains,
                            toggle: model.toggleGridPhoto, edit: model.editGridFile, include: { model.includeGridFiles($0) }) { url, selected, toggle in
                if model.folders.contains(where: { $0.url == url }) {
                    Button { model.showCollection(.folder(url)) } label: {
                        VStack(spacing: 6) {
                            Color.clear.aspectRatio(1.5, contentMode: .fit)
                                .overlay { Image(systemName: "folder").font(.largeTitle) }
                            Text(url.lastPathComponent).font(.caption).lineLimit(1).truncationMode(.middle)
                        }.padding(5).background(UITheme.color("filmstrip.cell"), in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(.plain).focusEffectDisabled().help(url.path)
                } else {
                    PhotoGridTile(name: url.lastPathComponent, file: url, disposition:model.gridDisposition(url), selected: selected, toggle: toggle).help(url.path)
                }
            }.overlay {
                if model.scanningFolder { ProgressView() }
                else if files.isEmpty && model.folders.isEmpty {
                    Text("Drop photos or folders here, or choose a device.").foregroundStyle(.secondary)
                }
            }
        }
    }

    @GestureState private var draggingFolder = false

    private func shortcutGesture(_ url: URL) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .global)
            .updating($draggingFolder) { _, active, _ in active = true }
            .onChanged { model.shortcutDrag.pointer = (url, $0.location) }
            .onEnded { gesture in
                model.shortcutDrag.pointer = nil
                guard model.shortcutDrag.target.contains(gesture.location),
                      case .volume(_, let directory) = model.collection, !model.activeVolumeIsOffline,
                      model.driveListing.canPin(url, in: directory) else { return }
                model.addFolders([url], open: false)
            }
    }

    @State private var highlightedItem: URL?

    private func driveTile(_ url: URL, icon: String, open: @escaping () -> Void) -> some View {
        VStack(spacing: 6) {
            Color.clear.aspectRatio(1.5, contentMode: .fit)
                .overlay { Image(systemName: icon).font(.system(size: 34)).foregroundStyle(.secondary) }
            Text(url.lastPathComponent).font(.caption).lineLimit(1).truncationMode(.middle)
        }.padding(5)
            .background(UITheme.color(highlightedItem == url ? "filmstrip.selected" : "filmstrip.cell"),
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: open)
            .onTapGesture { highlightedItem = url }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open() }
    }

    @ViewBuilder private func driveItem(_ item: DriveListing.Entry, root: URL, selected: Bool,
                                        toggle: @escaping () -> Void) -> some View {
        let url = item.url
        switch item.kind {
        case .folder:
            driveTile(url, icon: "folder.fill") {
                model.showCollection(.volume(root: root, directory: url))
            }
            .simultaneousGesture(shortcutGesture(url))
            .help("Double-click to open " + url.lastPathComponent + " or drag it to Folders")
        case .photo:
            PhotoGridTile(name: url.lastPathComponent, file: url,
                          copied: CopyBorder(copy: sync.deviceCopy, key: .file(url)),
                          disposition: model.gridDisposition(url), selected: selected, toggle: toggle).help(url.path)
        case .other:
            driveTile(url, icon: "doc") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                .help("Double-click to show " + url.lastPathComponent + " in Finder")
        }
    }

    private func volumeBrowser(_ root: URL, directory: URL) -> some View {
        let atRoot = directory.path == root.path
        let path = directory.pathComponents.dropFirst(root.pathComponents.count - 1).joined(separator: " / ")
        let selection = model.temporarySelection
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button { model.showCollection(.volume(root: root, directory: directory.deletingLastPathComponent())) } label: {
                    Image(systemName: "arrow.up")
                }.disabled(atRoot || model.activeVolumeIsOffline).help("Enclosing folder").accessibilityLabel("Enclosing folder")
                VStack(alignment: .leading, spacing: 3) {
                    Label(path, systemImage: atRoot ? "externaldrive" : "folder")
                        .font(.headline).lineLimit(1).truncationMode(.middle)
                        .gesture(shortcutGesture(directory))
                        .help("Drag this folder to Folders")
                    Text("Double-click to open · Drag a folder to Folders to save it")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                DeviceCopyBar(copy: sync.deviceCopy, sync: sync, source: .disk(root), enabled: !model.activeVolumeIsOffline)
                if !model.folderFiles.isEmpty {
                    Text("\(selection.count) of \(model.folderFiles.count) selected").font(.caption).foregroundStyle(.secondary)
                    Button("Select All") { model.selectGrid(true) }
                    Button("Clear") { model.selectGrid(false) }.disabled(selection.isEmpty)
                    Button("Edit Selected") {
                        if let id = model.collectionIDs.first { model.openCarouselItem(id) }
                    }.disabled(selection.isEmpty || model.collectionIDs.isEmpty)
                }
            }.padding(14)
            Divider()
            SourcePhotoGrid(items: model.driveListing.items, id: \.url, zoom: $model.gridZoom,
                            history: model.gridScroll, source: .drive(directory), keyboardTarget: model.gridKeyboardTarget,
                            isPhoto: { $0.kind == .photo }, selected: { selection.contains($0.url) },
                            toggle: { model.toggleGridPhoto($0.url, range: $1) }, edit: { model.editGridFile($0.url) },
                            include: { model.includeGridFiles($0.map(\.url)) }) { item, selected, toggle in
                driveItem(item, root: root, selected: selected, toggle: toggle)
            }
            .id(directory)
            .overlay {
                if model.scanningFolder { ProgressView() }
                else if model.activeVolumeIsOffline { Label("Drive is offline", systemImage: "externaldrive.badge.xmark") }
                else if let message = model.folderMessage {
                    VStack {
                        Text(message).foregroundStyle(.secondary)
                        Button("Retry") { model.showCollection(.volume(root: root, directory: directory)) }
                    }
                } else if model.driveListing.items.isEmpty { Text("This folder is empty.").foregroundStyle(.secondary) }
            }
        }
    }

    var body: some View {
        Group {
            if model.gridVisible, case .volume(let root, let directory) = model.collection {
                volumeBrowser(root, directory: directory)
                    .overlay { FolderDragFeedback(drag: model.shortcutDrag).allowsHitTesting(false) }
                    .onChange(of: draggingFolder) { _, active in
                        if !active { model.shortcutDrag.pointer = nil }
                    }
                    .onDisappear { model.shortcutDrag.pointer = nil }
            } else if model.gridVisible, model.collection == .all {
                allPhotos
            } else if model.gridVisible, let folder = model.currentFolder {
                let count = model.folderFiles.filter { folder.selected.contains($0) }.count
                VStack(spacing: 0) {
                    header(folder.url.lastPathComponent, count: count, total: model.folderFiles.count,
                           folder: folder.url, importing: false)
                    SourcePhotoGrid(items: model.folderFiles, id: \.self, zoom: $model.gridZoom,
                                    history: model.gridScroll, source: .folder(folder.url), keyboardTarget: model.gridKeyboardTarget,
                                    selected: folder.selected.contains, toggle: model.toggleGridPhoto,
                                    edit: model.editGridFile, include: { model.includeGridFiles($0) }) { file, selected, toggle in
                        PhotoGridTile(name: file.lastPathComponent, file: file, disposition:model.gridDisposition(file), selected: selected, toggle: toggle)
                    }
                    .id(folder.id)
                    .overlay {
                        if model.scanningFolder { ProgressView() }
                        else if model.folderFiles.isEmpty {
                            VStack(spacing: 12) {
                                Text(model.folderMessage ?? "No supported photos in this folder.").foregroundStyle(.secondary)
                                Button("Refresh") { model.showCollection(.folder(folder.url)) }
                            }
                        }
                    }
                }
            } else if model.gridVisible, let device = sync.active {
                VStack(spacing: 0) {
                    header(device.name, count: device.selected.count, total: device.slots.count,
                           folder: device.folder, importing: true)
                    SourcePhotoGrid(items: device.slots, id: \.id, zoom: $model.gridZoom,
                                    history: model.gridScroll, source: .device(device.id),
                                    visibilityChanged: sync.requestGridThumbnails, keyboardTarget: sync.keyboardTarget,
                                    selected: { device.selected.contains($0.id) },
                                    toggle: { slot, shift in
                                        if !sync.scanning || slot.local != nil { sync.toggle(slot.id, range: shift) }
                                    }, edit: { slot in
                                        if !sync.scanning || slot.local != nil { model.editDeviceFile(slot.id) }
                                    }, include: { slots in
                                        sync.include(slots.filter { !sync.scanning || $0.local != nil }.map(\.id))
                                    }) { slot, selected, toggle in
                        CameraGridTile(slot: slot, sync: sync, disposition:model.gridDisposition(slot.local), selected: selected,
                                       offline: slot.local == nil && !sync.available.contains(slot.id) && !sync.scanning,
                                       toggle: toggle)
                            .disabled(sync.scanning && slot.local == nil)
                    }
                    .id(device.id)
                    .overlay {
                        if device.slots.isEmpty {
                            if sync.scanning && device.folder == nil {
                                CameraScanNotice(stage: browser.scanStage ?? .preparing, camera: browser.active)
                            } else {
                                Text(sync.scanning ? "Reading photos…" : sync.error ?? (browser.status.isEmpty
                                     ? "No supported photos on this device." : browser.status)).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } else if let id = model.waitingForCamera, let index = sync.indices[id] {
                VStack(spacing: 12) {
                    if let image = sync.thumbnail(id) { Image(nsImage: image).resizable().scaledToFit() }
                    Label(sync.slots[index].capture.name, systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.secondary)
                    if sync.paused { Button("Resume Import") { sync.resume() } }
                }.padding(16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(UITheme.color("viewer.background"))
    }
}
