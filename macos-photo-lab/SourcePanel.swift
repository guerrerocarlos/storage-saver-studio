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

    private func heading(_ title: String) -> some View {
        Text(title).font(.caption.weight(.semibold)).tracking(0.7)
            .foregroundStyle(UITheme.color("text.secondary")).padding(.leading, 9).padding(.top, 12)
    }

    private func row(_ title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).frame(width: 17)
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9).frame(height: 30)
            .background(UITheme.color("overlay.ink").opacity(selected ? 0.15 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).focusEffectDisabled()
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                heading("LIBRARY")
                row("All Photos", icon: "photo.stack", selected: model.collection == .all) { model.showCollection(.all) }
                heading("DEVICES")
                ForEach(browser.cameras, id: \.self) { device in
                    cameraRow(id: device.studioID, name: device.name ?? "USB Camera", connected: true)
                }
                ForEach(offlineCameras) { saved in
                    cameraRow(id: saved.id, name: saved.name, connected: false)
                }
                ForEach(volumes, id: \.self) { volume in
                    row(volume.lastPathComponent, icon: "externaldrive", selected: false) {
                        model.chooseFolders(at: volume)
                    }.help("Choose a folder on " + volume.path)
                }
                if volumes.isEmpty && browser.cameras.isEmpty && offlineCameras.isEmpty {
                    Text("No devices connected").font(.caption).foregroundStyle(.secondary).padding(9)
                }
                HStack {
                    heading("FOLDERS")
                    Spacer()
                    Button { model.chooseFolders() } label: {
                        Image(systemName: "plus").frame(width: 26, height: 22)
                    }.buttonStyle(.plain).padding(.top, 10).help("Add folders").accessibilityLabel("Add folders")
                }
                ForEach(model.folders) { folder in
                    row(folder.url.lastPathComponent, icon: folder.importSelected == true ? "folder.badge.plus" : "folder",
                        selected: model.collection == .folder(folder.url) ||
                            (model.collection == .camera && sync.active?.folder == folder.url)) {
                        model.showCollection(.folder(folder.url))
                    }.help(folder.url.path).contextMenu {
                        Toggle("Import Selected", isOn: Binding(get: { folder.importSelected == true },
                            set: { model.setImportSelected($0, for: folder.url) })).disabled(!sync.ready)
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder.url]) }
                        Button("Remove from Sidebar") { model.removeFolder(folder.url) }
                    }
                    if sync.active?.folder == folder.url { importStatus }
                }
                if model.folders.isEmpty {
                    Text("Drop folders here to browse photos in place.")
                        .font(.callout).foregroundStyle(.secondary).padding(9)
                }
            }.padding(.horizontal, 9).padding(.bottom, 16)
        }
        .background(UITheme.color("window.chrome"))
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
            selected: model.collection == .camera && sync.activeID == id) {
            model.openCamera(id)
        }.disabled(!sync.ready)
        .help(connected ? "Browse photos and import only selected originals" : "Offline · Browse cached previews and local copies")
        if !connected {
            Text("Offline").font(.caption).foregroundStyle(.secondary).padding(.leading, 34)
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
private actor FolderThumbnails {
    static let shared = FolderThumbnails()
    private let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()

    func load(_ url: URL) -> NSImage? {
        guard !Task.isCancelled else { return nil }
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        guard let options = AdvancedSettings.defaults.dictionary["raw_options"] as? [String: Any],
              let bitmap = try? NativePipeline.thumbnailBitmap(url, options: options) else { return nil }
        let image = NSImage(cgImage: bitmap, size: NSSize(width: bitmap.width, height: bitmap.height))
        cache.setObject(image, forKey: url as NSURL, cost: bitmap.bytesPerRow * bitmap.height)
        return image
    }
}

private struct PhotoGridTile: View {
    let name: String
    let file: URL?
    var cameraPreview: NSImage? = nil
    var offline = false
    let selected: Bool
    let toggle: () -> Void
    @State private var thumbnail: NSImage?

    var body: some View {
        Button(action: toggle) {
            VStack(spacing: 6) {
                Rectangle().fill(UITheme.color("viewer.background")).aspectRatio(1.5, contentMode: .fit)
                    .overlay {
                        if let image = thumbnail ?? cameraPreview { Image(nsImage: image).resizable().scaledToFit().opacity(offline ? 0.5 : 1) }
                        else { Image(systemName: "photo").foregroundStyle(.secondary) }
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
    let selected: Bool
    let offline: Bool
    let toggle: () -> Void
    @State private var preview: NSImage?

    var body: some View {
        PhotoGridTile(name: slot.capture.name, file: slot.local, cameraPreview: preview,
                      offline: offline, selected: selected, toggle: toggle)
            .onAppear { preview = sync.thumbnail(slot.id) }
            .onReceive(sync.thumbnailReady) { id in
                if id == slot.id { preview = sync.thumbnail(id) }
            }
            .onDisappear { preview = nil }
    }
}

private struct SourcePhotoGrid<Item, ID: Hashable & Sendable, Tile: View>: View {
    let items: [Item]
    let id: KeyPath<Item, ID>
    @Binding var zoom: FolderGridZoom
    var visibilityChanged: (([ID]) -> Void)? = nil
    @ViewBuilder let tile: (Item) -> Tile
    @GestureState private var pinch: CGFloat = 1
    @State private var scrollAnchor: ID?

    var body: some View {
        GeometryReader { viewport in
            let inset: CGFloat = 14
            let layout = zoom.layout(available: viewport.size.width - 2 * inset, pinch: pinch)
            let column = GridItem(.fixed(layout.width), spacing: FolderGridZoom.spacing)
            ScrollView {
                LazyVGrid(columns: Array(repeating: column, count: layout.columns), spacing: FolderGridZoom.spacing) {
                    ForEach(items, id: id, content: tile)
                }
                .scrollTargetLayout()
                .padding(inset)
            }
            .scrollPosition(id: $scrollAnchor, anchor: .center)
            .onScrollTargetVisibilityChange(idType: ID.self, threshold: 0.01) { ids in
                visibilityChanged?(ids)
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
                Text("\(count) of \(total) selected · \(importing ? "Select to import" : "Click to toggle") · Shift-click a range")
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
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("All Photos").font(.headline)
                    Text("\(model.folders.count) folders · \(files.count) photos · Click to edit")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if model.scanningFolder { ProgressView().controlSize(.small) }
            }.padding(14)
            Divider()
            SourcePhotoGrid(items: model.folders.map(\.url) + files, id: \.self, zoom: $model.gridZoom) { url in
                if model.folders.contains(where: { $0.url == url }) {
                    Button { model.showCollection(.folder(url)) } label: {
                        VStack(spacing: 6) {
                            Color.clear.aspectRatio(1.5, contentMode: .fit)
                                .overlay { Image(systemName: "folder").font(.largeTitle) }
                            Text(url.lastPathComponent).font(.caption).lineLimit(1).truncationMode(.middle)
                        }.padding(5).background(UITheme.color("filmstrip.cell"), in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(.plain).focusEffectDisabled().help(url.path)
                } else {
                    PhotoGridTile(name: url.lastPathComponent, file: url, selected: false) {
                        model.openLibraryFile(url)
                    }.help(url.path)
                }
            }.overlay {
                if files.isEmpty && model.folders.isEmpty && !model.scanningFolder {
                    Text("Drop photos or folders here, or choose a device.").foregroundStyle(.secondary)
                }
            }
        }
    }

    var body: some View {
        Group {
            if model.gridVisible, model.collection == .all {
                allPhotos
            } else if model.gridVisible, let folder = model.currentFolder {
                let count = model.folderFiles.filter { folder.selected.contains($0) }.count
                VStack(spacing: 0) {
                    header(folder.url.lastPathComponent, count: count, total: model.folderFiles.count,
                           folder: folder.url, importing: false)
                    SourcePhotoGrid(items: model.folderFiles, id: \.self, zoom: $model.gridZoom) { file in
                        PhotoGridTile(name: file.lastPathComponent, file: file, selected: folder.selected.contains(file)) {
                            model.toggleGridPhoto(file, range: NSEvent.modifierFlags.contains(.shift))
                        }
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
                                    visibilityChanged: sync.requestGridThumbnails) { slot in
                        CameraGridTile(slot: slot, sync: sync, selected: device.selected.contains(slot.id),
                                       offline: slot.local == nil && !sync.available.contains(slot.id) && !sync.scanning) {
                            sync.toggle(slot.id, range: NSEvent.modifierFlags.contains(.shift))
                        }.disabled(sync.scanning && slot.local == nil)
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
