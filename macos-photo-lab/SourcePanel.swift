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
                    row(volume.lastPathComponent, icon: "externaldrive", selected: model.collection == .volume(volume)) {
                        model.showCollection(.volume(volume))
                    }.help("Choose a folder on " + volume.path)
                    .contextMenu {
                        Button("Unmount and Eject…", systemImage: "eject") { ejectingVolume = volume }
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
                .dropDestination(for: String.self) { values, _ in
                    let folders = values.compactMap(URL.init(string:)).filter { url in
                        url.isFileURL && (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    }
                    guard !folders.isEmpty else { return false }
                    model.addFolders(folders, open: false)
                    return true
                }
            }.padding(.horizontal, 9).padding(.bottom, 16)
        }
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
        .confirmationDialog("Unmount and eject \(ejectingVolume?.lastPathComponent ?? "drive")?",
            isPresented: Binding(get: { ejectingVolume != nil }, set: { if !$0 { ejectingVolume = nil } }),
            titleVisibility: .visible) {
            Button("Unmount and Eject", role: .destructive) {
                guard let volume = ejectingVolume else { return }
                ejectingVolume = nil
                if !NSWorkspace.shared.unmountAndEjectDevice(atPath: volume.path) {
                    model.showError("Couldn’t unmount and eject \(volume.lastPathComponent). Close any files using the drive and try again.")
                }
                refreshVolumes()
            }
            Button("Cancel", role: .cancel) { ejectingVolume = nil }
        } message: {
            Text("Folders on this drive will remain in the sidebar and appear dimmed until the drive is connected again.")
        }
        .onAppear { refreshVolumes() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in refreshVolumes() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in refreshVolumes() }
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

private struct PhotoGridTile: View {
    let name: String
    let file: URL?
    var cameraPreview: NSImage? = nil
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
            guard let file else { return }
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
        PhotoGridTile(name: slot.capture.name, file: slot.local, cameraPreview: preview,
                      offline: offline, disposition:disposition, selected: selected, toggle: toggle)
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
                            cell.index < firstPhoto ? [:] : [cell.index: $0]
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
                Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
                Text("\(count) of \(total) selected · \(importing ? "Select to import" : "Click to toggle") · Drag or Shift-click a range · Double-click to edit")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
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
            header("All Photos", count: model.librarySelection.count, total: files.count, folder: nil, importing: false)
            SourcePhotoGrid(items: model.scanningFolder ? [] : model.folders.map(\.url) + files,
                            id: \.self, zoom: $model.gridZoom, history: model.gridScroll, source: .all, keyboardTarget: model.gridKeyboardTarget,
                            firstPhoto: model.folders.count, selected: model.librarySelection.contains,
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

    private func volumeBrowser(_ volume: URL) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text(volume.lastPathComponent).font(.headline)
                Text("Choose a folder to add it to Folders, or drag it there to keep it in the sidebar.")
                    .font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            Divider()
            if model.activeVolumeIsOffline {
                Label("Drive is offline", systemImage: "externaldrive.badge.xmark")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.scanningFolder {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 145, maximum: 240), spacing: 12)], spacing: 12) {
                        ForEach([volume] + model.volumeDirectories, id: \.self) { folder in
                            let relative = folder.path == volume.path ? "Entire card" :
                                String(folder.path.dropFirst(volume.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                            Button { model.addFolders([folder], open: false) } label: {
                                VStack(spacing: 9) {
                                    Image(systemName: "folder.fill").font(.system(size: 34)).foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity).aspectRatio(1.6, contentMode: .fit)
                                    Text(relative).font(.caption).lineLimit(2).truncationMode(.middle)
                                }.padding(9).frame(maxWidth: .infinity)
                                    .background(UITheme.color("filmstrip.cell"), in: RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain).focusEffectDisabled()
                                .help("Click to add \(relative) to Folders, or drag it there")
                                .accessibilityLabel("Add folder \(relative) to Folders")
                                .draggable(folder.absoluteString)
                        }
                    }.padding(16)
                }
            }
        }.background(UITheme.color("viewer.background"))
    }

    var body: some View {
        Group {
            if model.gridVisible, case .volume(let volume) = model.collection {
                volumeBrowser(volume)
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
                            Text(sync.scanning ? "Reading photos…" : sync.error ?? (browser.status.isEmpty
                                 ? "No supported photos on this device." : browser.status)).foregroundStyle(.secondary)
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
