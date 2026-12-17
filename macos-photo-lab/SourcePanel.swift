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
                row("Camera Imports", icon: "tray.and.arrow.down", selected: model.collection == .imports) {
                    model.showCollection(.imports)
                }.help(CameraImport.destination.path)
                heading("DEVICES")
                ForEach(browser.cameras, id: \.self) { device in
                    row(device.name ?? "USB Camera", icon: "camera",
                        selected: model.collection == .camera && sync.camera === device) {
                        model.openCamera(device)
                    }.help("Browse and copy all photos to " + CameraImport.destination.path)
                    if sync.camera === device && !sync.slots.isEmpty {
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("\(sync.completed) of \(sync.slots.count) local").font(.caption.monospacedDigit())
                                ProgressView(value: Double(sync.completed), total: Double(sync.slots.count))
                                    .controlSize(.small)
                            }
                            if sync.pending {
                                Button { if sync.paused { sync.resume() } else { sync.pause() } } label: {
                                    Image(systemName: sync.paused ? "play.fill" : "pause.fill").frame(width: 22, height: 26)
                                }.buttonStyle(.plain).help(sync.paused ? "Resume import" : "Pause after this photo")
                                    .accessibilityLabel(sync.paused ? "Resume import" : "Pause import")
                            }
                        }.padding(.horizontal, 10).padding(.bottom, 6)
                        if let error = sync.error {
                            Text(error).font(.caption).padding(.horizontal, 10).textSelection(.enabled)
                        }
                    }
                }
                ForEach(volumes, id: \.self) { volume in
                    row(volume.lastPathComponent, icon: "externaldrive", selected: false) {
                        model.chooseFolders(at: volume)
                    }.help("Choose a folder on " + volume.path)
                }
                if volumes.isEmpty && browser.cameras.isEmpty {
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
                    row(folder.url.lastPathComponent, icon: "folder", selected: model.collection == .folder(folder.url)) {
                        model.showCollection(.folder(folder.url))
                    }.help(folder.url.path).contextMenu {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder.url]) }
                        Button("Remove from Sidebar") { model.removeFolder(folder.url) }
                    }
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
    let selected: Bool
    let toggle: () -> Void
    @State private var thumbnail: NSImage?

    var body: some View {
        Button(action: toggle) {
            VStack(spacing: 6) {
                Rectangle().fill(UITheme.color("viewer.background")).aspectRatio(1.5, contentMode: .fit)
                    .overlay {
                        if let image = thumbnail ?? cameraPreview { Image(nsImage: image).resizable().scaledToFit() }
                        else { Image(systemName: "photo").foregroundStyle(.secondary) }
                    }
                    .overlay(alignment: .topLeading) {
                        if file == nil {
                            Image(systemName: "arrow.triangle.2.circlepath").font(.caption.bold())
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
        .accessibilityValue(file == nil ? "On camera" : "")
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
    let open: () -> Void
    @State private var preview: NSImage?

    var body: some View {
        PhotoGridTile(name: slot.photo.name, file: slot.local, cameraPreview: preview,
                      selected: false, toggle: open)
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

    var body: some View {
        Group {
            if model.gridVisible, let folder = model.currentFolder {
                let count = model.folderFiles.filter { folder.selected.contains($0) }.count
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(folder.url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                            Text("\(count) of \(model.folderFiles.count) selected · Click to toggle · Shift-click a range")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Select All") { model.selectGrid(true) }.disabled(model.folderFiles.isEmpty)
                        Button("Clear") { model.selectGrid(false) }.disabled(count == 0)
                        Button("Edit Selected") {
                            if let id = model.collectionIDs.first { model.openCarouselItem(id) }
                        }.disabled(count == 0 || model.collectionIDs.isEmpty)
                    }.padding(14)
                    Divider()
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
            } else if model.gridVisible, model.collection == .camera, !sync.slots.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(sync.camera?.name ?? "USB Camera").font(.headline).lineLimit(1)
                        Text("\(sync.slots.count) photos · Click to edit or import next")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(14)
                    Divider()
                    SourcePhotoGrid(items: sync.slots, id: \.id, zoom: $model.gridZoom,
                                    visibilityChanged: sync.requestGridThumbnails) { slot in
                        CameraGridTile(slot: slot, sync: sync) { model.openCarouselItem(slot.id) }
                    }
                    .id(sync.slots.first?.id)
                }
            } else if let id = model.waitingForCamera, let index = sync.indices[id] {
                VStack(spacing: 12) {
                    if let image = sync.thumbnail(id) { Image(nsImage: image).resizable().scaledToFit() }
                    Label(sync.slots[index].photo.name, systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.secondary)
                    if sync.paused { Button("Resume Import") { sync.resume() } }
                }.padding(16)
            } else {
                Text(browser.status.isEmpty ? "Reading camera photos…" : browser.status).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(UITheme.color("viewer.background"))
    }
}
