import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ImageIO
import ImageCaptureCore

struct SavedSettings:Codable,Identifiable,Equatable {
    let id:UUID
    let name:String
    let created:Date
    var controls:Controls
    var advanced:AdvancedSettings
    static let learnedID=UUID(uuidString:"2C7480E1-A19A-4E8D-A72A-95F3B25471D1")!
    static var learned:SavedSettings {
        var a=AdvancedSettings.defaults
        a.baselineProfile="learned"
        return SavedSettings(id:learnedID,name:"Learned Manual Look",created:Date(timeIntervalSince1970:0),controls:.learned,advanced:a)
    }
    static let defaultID=UUID(uuidString:"F496C58A-09E6-40CB-B006-C2EE5DD5B95B")!
    static var neutral:SavedSettings {
        SavedSettings(id:defaultID,name:"Default Settings",created:Date(timeIntervalSince1970:1),controls:Controls(),advanced:.defaults)
    }
    var folderName:String {
        let cleaned=name.unicodeScalars.map{CharacterSet.alphanumerics.contains($0) || $0==" " || $0=="-" ? String($0):"_"}.joined()
        return String(cleaned.prefix(70))+"-"+String(id.uuidString.prefix(8))+"."+SettingsFolderNaming.suffix
    }
}

private func bitmapImage(_ image:CGImage)->NSImage {
    NSImage(cgImage:image,size:NSSize(width:image.width,height:image.height))
}

private func thumbnailImage(_ source:CGImageSource?)->NSImage? {
    guard let source=source,
          let image=CGImageSourceCreateThumbnailAtIndex(source,0,[
            kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,
            kCGImageSourceThumbnailMaxPixelSize:384,
            kCGImageSourceShouldCacheImmediately:true
          ] as CFDictionary) else{return nil}
    return NSImage(cgImage:image,size:NSSize(width:image.width,height:image.height))
}
private func thumbnailImage(data:Data)->NSImage? {
    thumbnailImage(CGImageSourceCreateWithData(data as CFData,nil))
}
private func thumbnailImage(url:URL)->NSImage? {
    thumbnailImage(CGImageSourceCreateWithURL(url as CFURL,nil))
}

final class PreviewDraftIndicator:ObservableObject {
    @Published private(set) var active=false
    func set(_ value:Bool) {if active != value {active=value}}
}

final class Model: ObservableObject {
    let cameraSync=CameraSync()
    var cameraBrowser:CameraBrowser {cameraSync.browser}
    @Published private(set) var collection:PhotoCollection = .all
    @Published private(set) var folders:[PhotoFolder] = {
        guard let data=UserDefaults.standard.data(forKey:"sourceFolders") else{return []}
        return (try? JSONDecoder().decode([PhotoFolder].self,from:data)) ?? []
    }()
    @Published private(set) var folderFiles:[URL]=[]
    @Published private(set) var driveListing=DriveListing()
    @Published private(set) var activeVolumeIsOffline=false
    @Published private(set) var gridVisible=false
    @Published var gridZoom=FolderGridZoom()
    let gridScroll=GridScrollHistory()
    let shortcutDrag=FolderShortcutDrag()
    var canStepZoom:Bool {gridVisible || (photo != nil && !cropEditing)}
    func stepZoom(inward:Bool) {
        if gridVisible {gridZoom.step(inward:inward)}
        else if !cropEditing {previewZoom.step(inward:inward)}
    }
    @Published private(set) var scanningFolder=false
    @Published private(set) var folderMessage:String?
    @Published private(set) var waitingForCamera:UUID? {
        didSet {if waitingForCamera==nil {extendingCameraRange=false}}
    }
    private var extendingCameraRange=false
    @Published var reconnectDevice:String?
    @Published private(set) var allFolderFiles:[[URL]]=[]
    @Published private(set) var temporarySelection=Set<URL>()
    private var showingEntireLibrary:Bool { collection == .all && temporarySelection.isEmpty }
    var libraryGrid:[URL] {
        LibraryGrid.files(folders:allFolderFiles,imported:cameraSync.imported,library:filmstrip.entries.map(\.source))
    }
    @Published var sourcesVisible=UserDefaults.standard.object(forKey:"sourcesVisible") as? Bool ?? true {
        didSet {UserDefaults.standard.set(sourcesVisible,forKey:"sourcesVisible")}
    }
    private var folderRange=GridSelectionRange<URL>()
    var gridKeyboardTarget:URL? {folderRange.keyboardTarget}
    private var scanGeneration=UUID()
    private var loadGeneration=UUID()
    private var folderRegistration:Task<Void,Never>?
    private let folderWriter=DispatchQueue(label:"Studio.folder-preferences",qos:.utility)
    var currentFolder:PhotoFolder? {
        guard case .folder(let url)=collection else{return nil}
        return folders.first{$0.url==url}
    }
    private var usesTemporarySelection:Bool {collection == .all || collection.driveRoot != nil}
    private var gridFiles:[URL] {collection == .all ? libraryGrid : folderFiles}
    private var gridSelection:Set<URL> {currentFolder?.selected ?? temporarySelection}
    var browsingSources:Bool {gridVisible || waitingForCamera != nil || (collection == .camera && filmstrip.selectedID == nil)}
    private func saveFolders() {
        let snapshot=folders
        folderWriter.async {
            if let data=try? JSONEncoder().encode(snapshot) {UserDefaults.standard.set(data,forKey:"sourceFolders")}
        }
    }

    // Keep editable entries in one library. A source supplies the visible order
    // for rendering, keyboard navigation, range selection and batch exports.
    var collectionIDs:[UUID] {
        if showingEntireLibrary {return filmstrip.chronologicalIDs}
        if collection == .camera {
            let slots=cameraSync.selectedSlots
            return filmstrip.cameraOrder(slots.map{($0.id,$0.local,$0.capture.date,$0.capture.name)})
        }
        return filmstrip.orderedSelection(gridSelection.intersection(gridFiles))
    }
    private func sourcePresentation(_ id:UUID)->FilmstripPresentationItem? {
        if let entry=filmstrip.entry(id:id) {return filmstripPresentationItem(entry)}
        guard collection == .camera,let index=cameraSync.indices[id] else{return nil}
        let slot=cameraSync.slots[index]
        let active=waitingForCamera==id
        return .init(id:id,source:URL(string:"camera://pending/"+id.uuidString)!,name:slot.capture.name,
            original:cameraSync.thumbnail(id),preview:nil,exported:false,phase:.original,rendered:false,
            disposition:.unmarked,selected:active,active:active,cameraOnly:slot.local==nil)
    }

    private func configureSources() {
        cameraSync.register = { [weak self] urls in await self?.registerOriginals(urls) }
        cameraSync.changed = { [weak self] in self?.cameraChanged() }
        cameraSync.thumbnailChanged = { [weak self] id in
            guard let self else{return}
            self.markFilmstripPresentation()
            if let owner=self.switchPreview?.owner,let entry=self.filmstrip.entry(id:owner),
               self.cameraSync.previewID(for:entry.source)==id {self.offerCachedSwitchPreview(for:owner)}
            if self.waitingForCamera==id {self.objectWillChange.send()}
        }
        cameraSync.notice = { [weak self] message in self?.showError(message) }
        cameraSync.reconnect = { [weak self] name in self?.reconnectDevice=name }
        cameraSync.disconnected = { [weak self] in
            guard let self,self.collection == .camera else{return}
            if self.waitingForCamera != nil {
                self.waitingForCamera=nil
                self.gridVisible=true
                self.reconnectDevice=self.cameraSync.active?.name
            }
            self.markFilmstripPresentation(urgent:true)
        }
        cameraSync.discover()
    }

    private func clearActivePhoto() {
        historyBoundary()
        pendingFilmstripSelection=nil
        waitingForCamera=nil
        filmstrip.deactivate(storing:editState,history:history)
        loadGeneration=UUID()
        busy=false
        switchPreview=nil;quickPreviewPending=nil
        previewCache.pin(nil)
        invalidateEstimate();previewGate.invalidateSource();loaded=false;ready=false
        photo=nil;liveSDRPhoto=nil;originalPhoto=nil;comparisonPhoto=nil;sourceURL=nil
        beginAdjustmentPreview();cancelComparison()
        rawWidth=0;rawHeight=0;originalBytes=0;outputSizes=[:];sizesExact=false;sizesPending=false
        history=EditHistory<EditState>();publishHistoryAvailability()
        name="No photo selected"
    }
    func showCollection(_ next:PhotoCollection) {
        guard !cropEditing,!imageFullscreen else{return}
        if case .folder(let url)=next,folders.first(where:{$0.url==url})?.importSelected==true {
            guard cameraSync.ready else{return}
            cameraSync.openFolder(url)
            showCollection(.camera)
            return
        }
        clearActivePhoto()
        scanGeneration=UUID()
        folderRange = .init();folderMessage=nil;scanningFolder=false
        gridVisible=true
        temporarySelection=[]
        collection=next
        driveListing=DriveListing()
        activeVolumeIsOffline=false
        folderFiles=[]
        markFilmstripPresentation(urgent:true)
        if case .folder(let folder)=next {
            scanningFolder=true
            let token=scanGeneration
            availabilityQueue.async {
                let result=Result{try PhotoFolder.contents(of:folder)}
                DispatchQueue.main.async {
                    guard token==self.scanGeneration else{return}
                    self.scanningFolder=false
                    switch result {
                    case .success(let files):
                        self.folderFiles=files
                        self.registerGridSelection()
                    case .failure(let error):self.folderMessage=error.localizedDescription
                    }
                }
            }
        } else if case .volume(_,let directory)=next {
            scanningFolder=true
            let token=scanGeneration
            availabilityQueue.async {
                let result=Result{try DriveListing.read(directory)}
                DispatchQueue.main.async {
                    guard token==self.scanGeneration else{return}
                    self.scanningFolder=false
                    switch result {
                    case .success(let listing):
                        self.driveListing=listing
                        self.folderFiles=listing.photos
                    case .failure(let error): self.folderMessage=error.localizedDescription
                    }
                }
            }
        } else if next == .camera {
            cameraChanged()
        } else {
            let token=scanGeneration
            let paths=folders.filter{$0.importSelected != true}.map(\.url)
            allFolderFiles=[]
            scanningFolder=true
            availabilityQueue.async {
                let files=paths.compactMap{try? PhotoFolder.contents(of:$0)}
                DispatchQueue.main.async {
                    guard self.scanGeneration==token else{return}
                    self.scanningFolder=false
                    self.allFolderFiles=files
                }
            }
        }
    }

    func browseDrive(_ root:URL) {
        if collection.driveRoot == root,!gridVisible,!cropEditing,!imageFullscreen {
            clearActivePhoto()
            gridVisible=true
            markFilmstripPresentation(urgent:true)
        } else {
            showCollection(.volume(root:root,directory:root))
        }
    }

    func volumeAvailabilityChanged(_ url:URL,mounted:Bool) {
        cameraSync.volumeChanged(url,mounted:mounted)
        if let root=collection.driveRoot,root.path==url.path {
            if mounted {showCollection(.volume(root:root,directory:root));return}
            activeVolumeIsOffline=true
            driveListing=DriveListing()
            temporarySelection=[]
        } else if let folder=currentFolder?.url,folder.path==url.path || folder.path.hasPrefix(url.path+"/") {
            if mounted {showCollection(.folder(folder));return}
        } else {return}
        scanGeneration=UUID()
        folderRegistration?.cancel()
        scanningFolder=false
        folderFiles=[]
        folderMessage="This drive is offline."
        markFilmstripPresentation(urgent:true)
    }

    func editDeviceFile(_ id:UUID) {
        guard gridVisible,collection == .camera,cameraSync.include([id]) else{return}
        openCarouselItem(id)
    }

    func setImportSelected(_ enabled:Bool,for url:URL) {
        guard !cropEditing,!imageFullscreen,let i=folders.firstIndex(where:{$0.url==url}) else{return}
        folders[i].importSelected=enabled
        saveFolders()
        if !enabled && cameraSync.active?.folder==url {cameraSync.reset()}
        showCollection(.folder(url))
    }

    func openCamera(_ id:String) {
        guard cameraSync.ready,!cropEditing,!imageFullscreen else{return}
        if let device=cameraBrowser.cameras.first(where:{$0.studioID==id}) {cameraSync.open(device)}
        else {cameraSync.openOffline(id)}
        showCollection(.camera)
    }
    func openManualImport() {
        guard !cameraSync.copyingCamera else {showMessage("Finish or stop Copy To before importing manually.");return}
        guard !cameraSync.transferring else {showMessage("Pause camera sync and let the current copy finish first.");return}
        if cameraSync.pending && !cameraSync.paused {showMessage("Pause camera sync before importing manually.");return}
        if collection == .camera {showCollection(.all)}
        cameraSync.reset()
        showingCameraImport=true
    }
    private func cameraChanged() {
        markFilmstripPresentation(urgent:true)
        scheduleViewport()
        guard collection == .camera else{return}
        guard cameraSync.activeID != nil else {showCollection(.all);return}
        // Only an explicit request may leave the grid when a copy finishes.
        if let id=waitingForCamera,let index=cameraSync.indices[id],
           let url=cameraSync.slots[index].local,let local=filmstrip.originalID(for:url) {
            if extendingCameraRange {
                waitingForCamera=nil
                selectFilmstrip(local,range:true,extending:true)
            } else {openCarouselItem(local)}
        }
    }

    func openCarouselItem(_ id:UUID,selection:FilmstripClickSelection = .replace) {
        if collection == .camera,let index=cameraSync.indices[id] {
            if let url=cameraSync.slots[index].local {
                if let local=filmstrip.originalID(for:url) {
                    openCarouselItem(local,selection:selection)
                } else {
                    // The copy can arrive just before library registration.
                    gridVisible=false
                    clearActivePhoto()
                    waitingForCamera=id
                    Task { @MainActor in
                        await registerOriginals([url])
                        guard collection == .camera,waitingForCamera==id,cameraSync.indices[id] != nil,
                              let local=filmstrip.originalID(for:url) else{return}
                        openCarouselItem(local,selection:selection)
                    }
                }
                return
            }
            gridVisible=false
            if waitingForCamera != id {clearActivePhoto();waitingForCamera=id}
            cameraSync.prioritize(id)
            requestCarouselPreviews(viewportIDs)
            markFilmstripPresentation(urgent:true)
            return
        }
        guard filmstrip.entry(id:id) != nil else{return}
        gridVisible=false
        waitingForCamera=nil
        selectFilmstripFromUser(id,selection:selection)
    }

    func addFolders(_ urls:[URL],open:Bool=true) {
        let paths=urls.map(\.standardizedFileURL)
        for url in paths where !folders.contains(where:{$0.url==url}) {
            let selected=Set(filmstrip.entries.filter{$0.source.deletingLastPathComponent()==url}.map(\.source))
            folders.append(PhotoFolder(url:url,selected:selected))
        }
        saveFolders()
        sourcesVisible=true
        if open,let first=paths.first {showCollection(.folder(first))}
    }
    func removeFolder(_ url:URL) {
        let wasActive=collection == .folder(url) || (collection == .camera && cameraSync.active?.folder==url)
        folders.removeAll{$0.url==url}
        if wasActive || (collection == .all && gridVisible) {showCollection(.all)}
        saveFolders()
    }
    func extendGridSelection(_ direction:Int) {
        guard reconnectDevice==nil else{return}
        if collection == .camera {cameraSync.extendSelection(direction);return}
        guard !scanningFolder else{return}
        if usesTemporarySelection {
            guard let next=folderRange.step(direction,in:gridFiles,selected:temporarySelection) else{return}
            temporarySelection=next
        } else {
            guard let folder=currentFolder,let i=folders.firstIndex(where:{$0.url==folder.url}),
                  let next=folderRange.step(direction,in:folderFiles,selected:folder.selected) else{return}
            folders[i].selected=next
            saveFolders()
        }
        registerGridSelection()
    }
    func toggleGridPhoto(_ file:URL,range:Bool) {
        let anchor=range ? folderRange.anchor:nil
        folderRange = .init(anchor ?? file,through:file,preserving:gridSelection)
        if usesTemporarySelection {
            if let folderAnchor=anchor {
                let files=gridFiles
                if let start=files.firstIndex(of:folderAnchor),let end=files.firstIndex(of:file) {
                    temporarySelection.formUnion(files[min(start,end)...max(start,end)])
                }
            } else {
                if !temporarySelection.insert(file).inserted {temporarySelection.remove(file)}
            }
            registerGridSelection()
            return
        }
        guard case .folder(let folder)=collection,let index=folders.firstIndex(where:{$0.url==folder}) else{return}
        folders[index].toggle(file,in:folderFiles,anchor:anchor)
        saveFolders()
        registerGridSelection()
    }
    func editGridFile(_ url:URL) {
        includeGridFiles([url],editFirst:true)
    }

    func includeGridFiles(_ files:[URL],editFirst:Bool=false) {
        guard gridVisible,let first=files.first else{return}
        folderRange = .init(first,through:files.last,preserving:gridSelection)
        if usesTemporarySelection {
            temporarySelection.formUnion(files)
        } else if let folder=currentFolder,let index=folders.firstIndex(where:{$0.url==folder.url}) {
            folders[index].selected.formUnion(files)
            saveFolders()
        } else {return}
        registerGridSelection(editing:editFirst ? first:nil)
    }
    func selectGrid(_ all:Bool) {
        if usesTemporarySelection {
            folderRange = .init()
            temporarySelection=all ? Set(gridFiles):[]
            registerGridSelection()
            return
        }
        if collection == .camera {cameraSync.selectAll(all);return}
        guard case .folder(let folder)=collection,let index=folders.firstIndex(where:{$0.url==folder}) else{return}
        folders[index].selected=all ? Set(folderFiles):[]
        folderRange = .init()
        saveFolders()
        registerGridSelection()
    }
    private func registerGridSelection(editing:URL?=nil) {
        markFilmstripPresentation(urgent:true)
        folderRegistration?.cancel()
        let selected=gridSelection
        let files=gridFiles
        let needed=files.filter{$0 != editing && selected.contains($0) && filmstrip.originalID(for:$0)==nil}
        guard editing != nil || !needed.isEmpty else{return}
        let source=scanGeneration
        folderRegistration=Task { @MainActor in
            // Open the double-clicked photo first, even in a large pending range.
            if let editing {
                await registerOriginals([editing])
                guard !Task.isCancelled else{return}
                if scanGeneration==source,gridVisible,let id=filmstrip.originalID(for:editing) {
                    openCarouselItem(id)
                }
            }
            for start in stride(from:0,to:needed.count,by:12) {
                guard !Task.isCancelled else{return}
                await registerOriginals(Array(needed[start..<min(needed.count,start+12)]))
            }
        }
    }

    @MainActor private func registerOriginals(_ urls:[URL]) async {
        let needed=urls.filter{filmstrip.originalID(for:$0)==nil}
        guard !needed.isEmpty else{return}
        let deviceDates=cameraSync.localCaptureDates
        let result=await Task.detached(priority:.utility) {
            var defaults:[URL:UnsavedSettings]=[:],hdr=Set<URL>(),checked=Set<URL>()
            var errorMessage:String?
            for url in needed {
                let folder=url.deletingLastPathComponent()
                if checked.insert(folder).inserted {
                    do {defaults[folder]=try FolderPhotoDefaults.load(for:url)}
                    catch {errorMessage=error.localizedDescription}
                }
                if PhotoSource.isRendered(url),AuxiliaryImage.calibratedHDR(url) != nil {hdr.insert(url)}
            }
            return (defaults,hdr,errorMessage,PhotoCaptureTime().dates(for:needed,deviceDates:deviceDates))
        }.value
        guard !Task.isCancelled else{return}
        let added=filmstrip.append(needed,initialState:editState,dates:result.3).added
        applyOriginalDefaults(added,hdrSources:result.1,folderDefaults:result.0)
        if let message=result.2 {showError(message)}
        scheduleViewport()
        persistSettings(deferred:true)
    }
    @Published var showingCameraImport=false
    let draftIndicator=PreviewDraftIndicator()
    typealias EditState=PhotoEditState
    lazy var previewZoom:PreviewZoomController = {
        let controller=PreviewZoomController()
        controller.presentationProvider={[weak self] in self?.currentPreviewPresentation}
        return controller
    }()
    struct FilmstripThumbnail {
        var original:NSImage?
        var preview:NSImage?
        var exported:NSImage?
        var exportedURL:URL?
        var exportRevision=0
        var renderState=ThumbnailRenderState()
        var aspectRatio:CGFloat?
        mutating func rememberAspect() {
            if let image=original ?? preview ?? exported,image.size.height>0 {aspectRatio=image.size.width/image.size.height}
        }
        var byteCost:Int {
            [original,preview,exported].compactMap{$0}.reduce(0){$0+Int(max(1,$1.size.width)*max(1,$1.size.height)*4)}
        }
        mutating func evictImages() {rememberAspect();original=nil;preview=nil;exported=nil}
        var rendered:Bool {renderState.everRendered}
    }
    let filmstripPresentation=FilmstripPresentationStore()
    @Published private(set) var filmstrip=FilmstripSession<EditState>(inherit:{ $0.inheritedEdits }) {
        didSet {markFilmstripPresentation(urgent:true)}
    }
    // Thumbnail completions are not Model.objectWillChange events.
    // Coalesce their native presentation separately from the editor.
    private(set) var filmstripThumbnails:[UUID:FilmstripThumbnail]=[:] {
        didSet {markFilmstripPresentation()}
    }
    private var filmstripPresentationDirty=false
    private var filmstripPresentationUrgent=false
    private var filmstripPresentationWork:DispatchWorkItem?
    private var previewCache=PreviewCache<RenderKey>()
    var previewHasCrop:Bool {filmstrip.selectedID.flatMap{previewCache.latest($0)}?.key.advanced.cropSelection.isIdentity==false}
    var scopeInput:ScopeInput? {
        guard let id=filmstrip.selectedID else{return nil}
        if showsOriginal {
            if let comparison=previewCache.latest(id)?.comparison {
                return .init(id:comparison.id,data:Data(),image:comparison.image)
            }
            return previewCache.original(id).map{.init(id:$0.id,data:Data(),image:$0.image)}
        }
        if let render=previewCache.latest(id) {
            if previewMode == .encoded,let encoded=encodedPresentation {
                return .init(id:render.encodedID,data:render.data,image:encoded.sdrBitmap)
            }
            return .init(id:render.id,data:render.data,image:render.sdrDisplay)
        }
        return nil
    }
    @Published private var switchPreview:PhotoSwitchPreview<NSImage>?
    var isShowingSwitchPreview:Bool {switchPreview != nil}
    var previewDisplayName:String {
        if let id=switchPreview?.owner {return filmstrip.entry(id:id)?.displayName ?? name}
        return name
    }
    private struct QuickPreviewRequest {
        let owner:UUID
        let source:URL
        let exported:URL?
        let encoded:Data?
    }
    private let quickPreviewQueue=DispatchQueue(label:"PhotoLab.instant-photo",qos:.userInitiated)
    private var quickPreviewPending:QuickPreviewRequest?
    private var quickPreviewRunning=false

    private func offerSwitchPreview(_ image:NSImage,quality:SwitchPreviewQuality,for owner:UUID) {
        guard var current=switchPreview,current.offer(image,quality:quality,owner:owner) else{return}
        switchPreview=current
        refreshMountedPreview()
    }
    private func offerCachedSwitchPreview(for id:UUID) {
        guard switchPreview?.owner==id,switchPreview?.quality != .completedRender else{return}
        if let frame=previewCache.latest(id)?.sdrDisplay ?? previewCache.latest(id)?.display {
            offerSwitchPreview(NSImage(cgImage:frame,size:NSSize(width:frame.width,height:frame.height)),quality:.completedRender,for:id)
            return
        }
        let thumb=filmstripThumbnails[id]
        if let image=thumb?.preview {offerSwitchPreview(image,quality:.editedThumbnail,for:id)}
        else if let image=thumb?.exported {offerSwitchPreview(image,quality:.exportedThumbnail,for:id)}
        else if let original=previewCache.original(id) {
            offerSwitchPreview(bitmapImage(original.image),quality:.developedOriginal,for:id)
        } else if let image=thumb?.original ?? filmstrip.entry(id:id).flatMap({cachedGridPreview($0.source)}) {
            offerSwitchPreview(image,quality:.originalThumbnail,for:id)
        }
    }
    private func prepareSwitchPreview(_ entry:FilmstripSession<EditState>.Entry) {
        let id=entry.id
        guard switchPreview?.owner != id else{return}
        switchPreview=PhotoSwitchPreview(owner:id)
        offerCachedSwitchPreview(for:id)
        // A new owner is authoritative immediately, even when its only
        // current presentation is blank. Never keep the outgoing photo.
        refreshMountedPreview()
        let encoded=previewCache.latest(id)?.data
        let exported=filmstripThumbnails[id]?.exportedURL
        let canUpgradeOriginal=exported != nil && switchPreview?.quality == .developedOriginal
        if switchPreview?.image==nil || canUpgradeOriginal || (encoded?.isEmpty==false && switchPreview?.quality != .completedRender) {
            quickPreviewPending=QuickPreviewRequest(owner:id,source:entry.source,exported:exported,encoded:encoded)
            startQuickPreview()
        } else {quickPreviewPending=nil}
    }
    private func finishSwitchPreview(for id:UUID?) {
        guard let id,switchPreview?.owner==id else{return}
        switchPreview=nil;quickPreviewPending=nil
    }
    private func startQuickPreview() {
        guard !quickPreviewRunning,let job=quickPreviewPending else{return}
        quickPreviewPending=nil
        guard switchPreview?.owner==job.owner else{return}
        quickPreviewRunning=true
        quickPreviewQueue.async {
            var image:NSImage?,quality=SwitchPreviewQuality.embedded
            if let data=job.encoded,!data.isEmpty,let cached=NSImage(data:data) {
                image=cached;quality = .completedRender
            } else if let url=job.exported,let exported=thumbnailImage(url:url) {
                image=exported;quality = .exportedThumbnail
            } else if let embedded=NativePipeline.embeddedThumbnailBitmap(job.source) {
                image=NSImage(cgImage:embedded,size:NSSize(width:embedded.width,height:embedded.height))
            }
            DispatchQueue.main.async {
                self.quickPreviewRunning=false
                if let image {self.offerSwitchPreview(image,quality:quality,for:job.owner)}
                self.startQuickPreview()
            }
        }
    }
    private var pendingFilmstripSelection:UUID? {didSet {if oldValue != pendingFilmstripSelection {markFilmstripPresentation(urgent:true)}}}
    var filmstripCenterID:UUID? {waitingForCamera ?? pendingFilmstripSelection ?? filmstrip.selectedID}
    private let availabilityQueue=DispatchQueue(label:"PhotoLab.source-availability",qos:.utility)
    private var checkingAvailability=false
    private var pendingCarouselRemovals=Set<UUID>()
    private struct RemovedPhotoAssets {
        let thumbnail:FilmstripThumbnail?
        let original:PreviewCache<RenderKey>.Original?
        let render:PreviewCache<RenderKey>.Render?
    }
    private struct CarouselRemoval {
        let time:TimeInterval
        let removal:FilmstripSession<EditState>.Removal
        let assets:[UUID:RemovedPhotoAssets]
    }
    private var carouselUndo:[CarouselRemoval]=[]
    private var carouselRedo:[CarouselRemoval]=[]
    private var pendingCarouselRedo=false

    private let thumbnailQueue=DispatchQueue(label:"PhotoLab.thumbnails",qos:.utility)
    private var thumbnailWorker:Worker?
    private struct ThumbnailJob {
        let id:UUID
        let source:URL
        let state:EditState
        let revision:Int
    }
    private let backgroundPreviewQueue=DispatchQueue(label:"PhotoLab.filmstrip-preview",qos:.utility)
    private var backgroundPreviewWorker:Worker?
    private var backgroundJobs:[UUID:ThumbnailJob]=[:]
    private var backgroundOrder:[UUID]=[]
    private var backgroundRendering=false
    private var backgroundActiveID:UUID?
    private var filmstripScrolling=false
    private var staticCarouselPaused=false
    private var staticCarouselWindow:StaticCarouselWindow?
    private var staticCarouselLoad:Task<Void,Never>?
    private var viewportIDs:[UUID]=[]
    private var viewportSet=Set<UUID>()
    private let viewportDebounce=PreviewDebouncer()
    private var thumbnailBudget=ThumbnailResidencyBudget()
    private var deferredThumbnailActions:[()->Void]=[]
    private var originalJobs:[UUID:URL]=[:]
    private var originalOrder:[UUID]=[]
    private var originalRunning:UUID?
    private var exportThumbnailRequests=Set<UUID>()
    private var cacheThumbnailRequests=Set<UUID>()
    private func wantedThumbnail(_ id:UUID)->Bool {id==filmstrip.selectedID || id==pendingFilmstripSelection || viewportSet.contains(id)}
    private var thumbnailMotion:Bool {filmstripScrolling || sliderDraft != nil || staticCarouselPaused}
    private func cachedGridPreview(_ url:URL)->NSImage? {
        cameraSync.thumbnail(for:url) ?? FolderThumbnails.cached(url)
    }
    private func requestCarouselPreviews(_ ids:[UUID]) {
        let slots=ids.compactMap { id -> UUID? in
            if let entry=filmstrip.entry(id:id) {return cameraSync.previewID(for:entry.source)}
            return cameraSync.indices[id] == nil ? nil:id
        }
        cameraSync.requestThumbnails([waitingForCamera].compactMap{$0}+slots)
    }
    private func filmstripPresentationItem(_ entry:FilmstripSession<EditState>.Entry)->FilmstripPresentationItem {
        let thumbnail=filmstripThumbnails[entry.id] ?? FilmstripThumbnail()
        let cached=thumbnail.original == nil || (thumbnail.rendered && thumbnail.preview == nil) ? cachedGridPreview(entry.source):nil
        return .init(id:entry.id,source:entry.source,name:entry.displayName,
            original:thumbnail.original ?? cached,preview:thumbnail.preview ?? thumbnail.exported,exported:thumbnail.exportedURL != nil,
            phase:thumbnail.renderState.visiblePhase,rendered:thumbnail.rendered,disposition:entry.disposition,
            selected:filmstrip.selectedIDs.contains(entry.id),active:filmstrip.selectedID==entry.id,aspect:thumbnail.aspectRatio,exportedURL:thumbnail.exportedURL,
            cachedPreview:cached)
    }
    private func markFilmstripPresentation(urgent:Bool=false) {
        filmstripPresentationDirty=true
        let expedite=urgent && !filmstripPresentationUrgent
        filmstripPresentationUrgent=filmstripPresentationUrgent || urgent
        guard !thumbnailMotion || filmstripPresentationUrgent else{return}
        if let current=filmstripPresentationWork {
            if !expedite {return}
            current.cancel()
        }
        let work=DispatchWorkItem {[weak self] in self?.flushFilmstripPresentation()}
        filmstripPresentationWork=work
        if filmstripPresentationUrgent {DispatchQueue.main.async(execute:work)}
        else {DispatchQueue.main.asyncAfter(deadline:.now()+0.055,execute:work)}
    }
    private func flushFilmstripPresentation() {
        filmstripPresentationWork=nil
        guard filmstripPresentationDirty,(!thumbnailMotion || filmstripPresentationUrgent) else{return}
        filmstripPresentationDirty=false;filmstripPresentationUrgent=false
        // Snapshot only upon mutation, never as part of ContentView.body or
        // scrolling. The view owns immutable NSImages until the next publish.
        let items=collectionIDs.compactMap(sourcePresentation)
        filmstripPresentation.publish(items,active:filmstripCenterID)
    }
    private struct StaticCarouselJob {
        let item:FilmstripPresentationItem
        let state:EditState?
    }
    var canOpenStaticCarousel:Bool {
        staticCarouselWindow != nil || (!filmstrip.entries.isEmpty && !busy && !exporting && !cropEditing && !imageFullscreen)
    }
    private func setStaticCarouselPaused(_ paused:Bool) {
        guard staticCarouselPaused != paused else{return}
        staticCarouselPaused=paused
        if !paused {scheduleViewport()}
    }
    @MainActor func openStaticCarousel() {
        if let window=staticCarouselWindow {window.makeKeyAndOrderFront(nil);return}
        guard canOpenStaticCarousel else{return}
        historyBoundary()
        let entries=collectionIDs.compactMap{filmstrip.entry(id:$0)},total=entries.count
        // A fully mounted static strip is deliberately limited to 128
        // 384px photos (~72 MiB of thumbnail pixels), centered on the
        // active photo if the user's carousel is much larger.
        let limit=128
        let index=entries.firstIndex(where:{$0.id==filmstrip.selectedID}) ?? 0
        let start=max(0,min(total-limit,index-limit/2))
        let active=filmstrip.selectedID
        let jobs=entries.dropFirst(start).prefix(limit).map {entry in
            StaticCarouselJob(item:filmstripPresentationItem(entry),
                              state:entry.opened ? (entry.id==active ? editState:entry.state):nil)
        }
        let height=CGFloat(FilmstripSizing.clamped(UserDefaults.standard.object(forKey:"filmstripThumbnailHeight") as? Double ?? FilmstripSizing.initial))
        let screenWidth=NSApp.keyWindow?.screen?.visibleFrame.width ?? NSScreen.main?.visibleFrame.width ?? 1200
        let width=max(440,min(NSApp.keyWindow?.contentView?.bounds.width ?? 1000,screenWidth-32))
        let window=StaticCarouselWindow(width:width,thumbnailHeight:height)
        staticCarouselWindow=window
        window.onFocusChange={[weak self] paused in self?.setStaticCarouselPaused(paused)}
        window.onClose={[weak self] in
            self?.staticCarouselLoad?.cancel()
            self?.staticCarouselLoad=nil;self?.staticCarouselWindow=nil
            self?.setStaticCarouselPaused(false)
        }
        setStaticCarouselPaused(true)
        window.makeKeyAndOrderFront(nil)
        staticCarouselLoad=Task.detached(priority:.utility) {[weak window] in
            // Freeze resident miniatures. Only previously evicted/missing
            // thumbnails are recreated, on an independent worker, before
            // displaying the static scroll view. No JPEG/AVIF export and
            // no changes to the editor's thumbnail or preview caches.
            var worker:Worker?
            var result:[FilmstripPresentationItem]=[]
            for job in jobs {
                if Task.isCancelled {return}
                let item=job.item
                var image=item.normal
                if image==nil {
                    do {
                        if worker==nil {worker=try Worker(quality:.utility)}
                        var request:[String:Any]=["op":"thumbnail_bitmap","path":item.source.path,
                            "raw_options":AdvancedSettings.defaults.dictionary["raw_options"]!]
                        if let state=job.state {
                            request=["op":"filmstrip_thumbnail","path":item.source.path,
                                "settings":state.controls.dictionary,"advanced":state.advanced.dictionary]
                        }
                        let response=try worker!.request(request)
                        image=(response["raster"] as? CarouselRaster).flatMap{FilmstripThumbnailImage.make($0.image)}
                    } catch {
                        image=item.original ?? thumbnailImage(url:item.source)
                    }
                }
                result.append(item.frozen(image:image))
            }
            if Task.isCancelled {return}
            let snapshot=result
            await MainActor.run {[weak window] in window?.install(items:snapshot,total:total)}
        }
    }
    func setFilmstripViewport(_ ids:[UUID]) {
        guard ids != viewportIDs else{return}
        viewportIDs=ids;viewportSet=Set(ids)
        if !thumbnailMotion {scheduleViewport()}
    }
    func setFilmstripScrolling(_ active:Bool) {
        guard filmstripScrolling != active else{return}
        filmstripScrolling=active
        if !active {scheduleViewport()}
    }
    private func scheduleViewport() {
        if filmstripPresentationDirty {markFilmstripPresentation()}
        if settingsSnapshotDeferredForMotion && !thumbnailMotion {scheduleDeferredSettingsSnapshot()}
        viewportDebounce.schedule(delay:0.035){[weak self] in self?.serviceViewport()}
    }
    private func serviceViewport() {
        guard !thumbnailMotion,!cropEditing else{return}
        let actions=deferredThumbnailActions;deferredThumbnailActions.removeAll()
        for action in actions {action()}
        // Only demand the visible neighborhood and active photo. Metadata
        // remains resident even if all of a photo's decoded images are evicted.
        let ids=([filmstrip.selectedID].compactMap{$0}+viewportIDs)
        requestCarouselPreviews(ids)
        for id in ids.reversed() {thumbnailBudget.touch(id)}
        var seen=Set<UUID>()
        for id in ids where seen.insert(id).inserted {
            guard let entry=filmstrip.entry(id:id) else{continue}
            let thumb=filmstripThumbnails[id] ?? FilmstripThumbnail()
            if entry.id != filmstrip.selectedID && entry.opened &&
                (thumb.preview==nil || thumb.renderState.phase != .complete) &&
                backgroundJobs[id]==nil && backgroundActiveID != id {
                queueBackgroundPreview(entry,state:entry.state)
            } else if thumb.original==nil {
                queueOriginalThumbnail(entry)
            }
            if thumb.preview==nil,thumb.exported==nil,let url=thumb.exportedURL {queueStoredExportThumbnail(id:id,url:url)}
        }
        let rank=Dictionary(uniqueKeysWithValues:viewportIDs.enumerated().map{($0.element,$0.offset)})
        backgroundOrder.sort{(rank[$0] ?? Int.max)<(rank[$1] ?? Int.max)}
        originalOrder.sort{(rank[$0] ?? Int.max)<(rank[$1] ?? Int.max)}
        trimFilmstripImages()
        startOriginalThumbnail()
        startBackgroundPreview()
    }
    private func backgroundThumbnailResult(_ action:@escaping()->Void) {
        if thumbnailMotion {deferredThumbnailActions.append(action)} else {action()}
    }
    private func noteThumbnail(_ id:UUID) {
        if switchPreview?.owner==id {offerCachedSwitchPreview(for:id)}
        thumbnailBudget.touch(id)
        if !thumbnailMotion {trimFilmstripImages()}
    }
    private func trimFilmstripImages() {
        var costs:[UUID:Int]=[:]
        for (id,thumb) in filmstripThumbnails where thumb.byteCost>0 {costs[id]=thumb.byteCost}
        let protect=viewportSet.union([filmstrip.selectedID].compactMap{$0})
        let evict=thumbnailBudget.evictions(costs:costs,protected:protect)
        guard !evict.isEmpty else{return}
        var copy=filmstripThumbnails
        for id in evict {copy[id]?.evictImages()}
        filmstripThumbnails=copy
    }
    private var backgroundReady=false
    private let backgroundDebouncer=PreviewDebouncer()

    private func queueBackgroundPreview(_ entry:FilmstripSession<EditState>.Entry,state:EditState) {
        let id=entry.id
        if wantedThumbnail(id),let cached=previewCache.matching(id,key:renderKey(source:entry.source,state:state)),
           previewCache.original(id) != nil {
            cancelBackgroundPreview(id)
            let revision=filmstripThumbnails[id,default:FilmstripThumbnail()].renderState.queue()
            _=filmstripThumbnails[id,default:FilmstripThumbnail()].renderState.complete(revision)
            if filmstripThumbnails[id]?.preview != nil {filmstripThumbnails[id]?.preview=nil}
            queueCachedThumbnail(cached,for:id)
            if filmstripThumbnails[id]?.original==nil {queueOriginalThumbnail(entry)}
            return
        }
        let revision:Int
        if let state=filmstripThumbnails[id]?.renderState,state.phase == .pending {
            revision=state.revision
        } else {
            revision=filmstripThumbnails[id,default:FilmstripThumbnail()].renderState.queue()
        }
        guard wantedThumbnail(id) else{cancelBackgroundPreview(id);return}
        if backgroundJobs[id]==nil {backgroundOrder.append(id)}
        backgroundJobs[id]=ThumbnailJob(id:id,source:entry.source,state:state,revision:revision)
        backgroundReady=false
        backgroundDebouncer.schedule {[weak self] in
            self?.backgroundReady=true
            self?.startBackgroundPreview()
        }
    }
    private func cancelBackgroundPreview(_ id:UUID) {
        backgroundJobs.removeValue(forKey:id)
        backgroundOrder.removeAll{$0==id}
        // A new live-load revision invalidates any background response.
    }
    private func startBackgroundPreview() {
        guard backgroundReady && !backgroundRendering && originalRunning==nil && !exporting && !cropEditing && !thumbnailMotion else{return}
        while !backgroundOrder.isEmpty {
            let id=backgroundOrder.removeFirst()
            guard let job=backgroundJobs.removeValue(forKey:id),id != filmstrip.selectedID,wantedThumbnail(id) else{continue}
            guard filmstripThumbnails[id]?.renderState.revision==job.revision else{continue}
            backgroundRendering=true;backgroundActiveID=id
            filmstripThumbnails[id,default:FilmstripThumbnail()].renderState.begin(job.revision)
            let needsOriginal=filmstripThumbnails[id]?.original==nil
            backgroundPreviewQueue.async {
                do {
                    if self.backgroundPreviewWorker==nil {self.backgroundPreviewWorker=try Worker(quality:.utility,cpuBudget:2)}
                    let r=try self.backgroundPreviewWorker!.request(["op":"filmstrip_thumbnail","path":job.source.path,
                        "settings":job.state.controls.dictionary,"advanced":job.state.advanced.dictionary,
                        "include_original":needsOriginal,"original_options":AdvancedSettings.defaults.dictionary["raw_options"]!])
                    let raster=r["raster"] as? CarouselRaster
                    let thumb=raster.flatMap{FilmstripThumbnailImage.make($0.image)}
                    let original=raster?.original.flatMap{FilmstripThumbnailImage.make($0)}
                    DispatchQueue.main.async {
                        self.backgroundThumbnailResult {
                            if self.filmstrip.entry(id:id) != nil,
                               self.filmstripThumbnails[id]?.renderState.revision==job.revision {
                                var value=self.filmstripThumbnails[id] ?? FilmstripThumbnail()
                                if let thumb=thumb,self.wantedThumbnail(id) {
                                    _=value.renderState.complete(job.revision)
                                    value.preview=thumb;value.original=value.original ?? original
                                    value.rememberAspect()
                                    self.filmstripThumbnails[id]=value
                                    self.noteThumbnail(id)
                                    self.persistSettings(deferred:true)
                                } else {value.renderState.failed(job.revision);self.filmstripThumbnails[id]=value}
                            }
                            self.backgroundRendering=false;self.backgroundActiveID=nil
                            self.startBackgroundPreview();self.startOriginalThumbnail()
                        }
                    }
                } catch {
                    self.backgroundPreviewWorker=nil
                    DispatchQueue.main.async {
                        self.backgroundThumbnailResult {
                            if self.filmstrip.entry(id:id) != nil,self.filmstripThumbnails[id]?.renderState.revision==job.revision {
                                self.filmstripThumbnails[id,default:FilmstripThumbnail()].renderState.failed(job.revision)
                            }
                            self.backgroundRendering=false;self.backgroundActiveID=nil
                            self.startBackgroundPreview();self.startOriginalThumbnail()
                        }
                    }
                }
            }
            return
        }
    }
    private func syncSelectedEdits(before:EditState,after:EditState,replace:Bool=false,transform:((EditState)->EditState)?=nil) {
        guard historyEnabled,filmstrip.selectedIDs.count>1,replace || before != after else{return}
        let changed=filmstrip.updateSelectedOthers(inheriting:before,at:ProcessInfo.processInfo.systemUptime,
            tracking:NSEvent.pressedMouseButtons & 1 != 0) {target in
            if let transform=transform{return transform(target)}
            if replace {return after}
            var next=target
            next.controls.applyChanges(from:before.controls,to:after.controls)
            next.advanced.applyChanges(from:before.advanced,to:after.advanced,hdrStrength:target.controls.hdr)
            if before.advanced.outputFamily != after.advanced.outputFamily {next.controls.hdr=after.controls.hdr}
            next.advanced.syncFavorites(hdrStrength:next.controls.hdr)
            if !next.controls.editMatches(target.controls) || !next.advanced.editMatches(target.advanced) {next.editTouched=true}
            if !next.advanced.curvesMatch(target.advanced) {next.curvesTouched=true}
            return next
        }
        for entry in changed {queueBackgroundPreview(entry,state:entry.state)}
    }
    let notices=PreviewNoticeCenter()
    private func showMessage(_ message:String) {notices.show(message)}
    func showError(_ message:String) {notices.show(message,isError:true)}
    private func clipboardSettings()->UnsavedSettings? {
        PhotoSettingsClipboard.read(from:.general)
    }
    var canPastePhotoSettings:Bool {clipboardSettings() != nil}
    func copyPhotoSettings() {
        guard let source=filmstrip.clipboardSource(activeState:editState,preferredID:pendingFilmstripSelection) else {
            showMessage("Select a photo to copy adjustments");return
        }
        let state=source.state
        let snapshot=UnsavedSettings(controls:state.controls,advanced:state.advanced,editTouched:state.editTouched,curvesTouched:state.curvesTouched)
        let calibration=AutoExposureCalibration(target:autoExposureTarget,highlightCeiling:autoExposureHighlightCeiling)
        if PhotoSettingsClipboard.write(snapshot,calibration:calibration,to:.general) {
            showMessage("Copied adjustments from "+source.entry.displayName)
        }else{showError("Could not copy adjustments")}
    }
    func pastePhotoSettings(mergeOnly:Bool=false) {
        guard !filmstrip.selectedIDs.isEmpty else{showMessage("Select a photo to paste adjustments");return}
        guard let full=clipboardSettings() else{showMessage("Clipboard has no photo settings");return}
        let text=NSPasteboard.general.string(forType:.string)?.data(using:.utf8)
        let compact=text.flatMap{(try? CompactPhotoSettings.decode($0)) != nil ? $0:nil}
        let calibration=AutoExposureCalibration(target:autoExposureTarget,highlightCeiling:autoExposureHighlightCeiling)
        // Native and legacy full snapshots can be reduced to their explicit
        // non-default values; sparse text retains explicitly written zeros.
        let patch=compact ?? (try? CompactPhotoSettings.encode(full))
        let transform:(EditState)->EditState={target in
            var snapshot=full
            if mergeOnly {
                let base=UnsavedSettings(controls:target.controls,advanced:target.advanced,editTouched:target.editTouched,curvesTouched:target.curvesTouched)
                guard let patch=patch,let merged=try? CompactPhotoSettings.decode(patch,onto:base) else{return target}
                snapshot=merged
            }
            snapshot.advanced.migrateCurves()
            snapshot.advanced.syncFavorites(hdrStrength:snapshot.controls.hdr)
            return EditState(controls:snapshot.controls,advanced:snapshot.advanced,profile:UnsavedSettings.selectionID,editTouched:snapshot.editTouched,curvesTouched:snapshot.curvesTouched)
        }
        let before=editState
        let destinationCount=filmstrip.selectedIDs.count
        if let id=filmstrip.selectedID,filmstrip.selectedIDs.contains(id) {
            let next=transform(before)
            atomicEdit(replaceSelected:true,transformSelected:transform) {
                controls=next.controls;advanced=next.advanced
                activeSavedProfile=next.profile
                editTouched=next.editTouched;curvesTouched=next.curvesTouched
                UserDefaults.standard.set(UnsavedSettings.selectionID.uuidString,forKey:"savedProfileID")
            }
        }else {
            // A clicked thumbnail can be highlighted while an older source is
            // still loading. Do not modify that older source's live editor.
            let changed=filmstrip.updateSelectedOthers(inheriting:before,at:ProcessInfo.processInfo.systemUptime,tracking:false,transform:transform)
            for entry in changed {queueBackgroundPreview(entry,state:entry.state)}
            persistSettings()
        }
        if let compact=compact,let newCalibration=try? CompactPhotoSettings.calibration(compact,onto:mergeOnly ? calibration:AutoExposureCalibration()) {
            autoExposureTarget=newCalibration.target;autoExposureHighlightCeiling=newCalibration.highlightCeiling
        }
        historyRevision+=1
        showMessage((mergeOnly ? "Merged":"Pasted")+" adjustments to "+(destinationCount==1 ? "selected photo":"\(destinationCount) photos"))
    }
    private func queueOriginalThumbnail(_ entry:FilmstripSession<EditState>.Entry) {
        let id=entry.id
        guard wantedThumbnail(id),filmstripThumbnails[id]?.original==nil,originalRunning != id,originalJobs[id]==nil else{return}
        originalJobs[id]=entry.source;originalOrder.append(id)
        startOriginalThumbnail()
    }
    private func startOriginalThumbnail() {
        guard originalRunning==nil,!backgroundRendering,!thumbnailMotion,!cropEditing,!exporting else{return}
        while !originalOrder.isEmpty {
            let id=originalOrder.removeFirst()
            guard let url=originalJobs.removeValue(forKey:id),wantedThumbnail(id),filmstripThumbnails[id]?.original==nil else{continue}
            originalRunning=id
            let defaults=AdvancedSettings.defaults.dictionary["raw_options"] as! [String:Any]
            thumbnailQueue.async {
                var picture:NSImage?
                do {
                    if self.thumbnailWorker==nil {self.thumbnailWorker=try Worker(quality:.utility,cpuBudget:2)}
                    let r=try self.thumbnailWorker!.request(["op":"thumbnail_bitmap","path":url.path,"raw_options":defaults])
                    picture=(r["raster"] as? CarouselRaster).flatMap{FilmstripThumbnailImage.make($0.image)}
                } catch {self.thumbnailWorker=nil}
                DispatchQueue.main.async {
                    self.backgroundThumbnailResult {
                        if self.filmstrip.entry(id:id) != nil,self.wantedThumbnail(id),
                           self.filmstripThumbnails[id]?.original==nil,let picture=picture {
                            var value=self.filmstripThumbnails[id] ?? FilmstripThumbnail()
                            value.original=picture;value.rememberAspect();self.filmstripThumbnails[id]=value
                            self.noteThumbnail(id)
                        }
                        self.originalRunning=nil;self.startBackgroundPreview();self.startOriginalThumbnail()
                    }
                }
            }
            return
        }
    }
    private func queueStoredExportThumbnail(id:UUID,url:URL) {
        guard wantedThumbnail(id),filmstripThumbnails[id]?.preview==nil,!exportThumbnailRequests.contains(id) else{return}
        exportThumbnailRequests.insert(id)
        thumbnailQueue.async {
            let picture=thumbnailImage(url:url)
            DispatchQueue.main.async {
                self.backgroundThumbnailResult {
                    self.exportThumbnailRequests.remove(id)
                    if self.wantedThumbnail(id),self.filmstripThumbnails[id]?.exportedURL==url,
                       self.filmstripThumbnails[id]?.preview==nil,let picture=picture {
                        var value=self.filmstripThumbnails[id] ?? FilmstripThumbnail()
                        value.exported=picture;value.rememberAspect();self.filmstripThumbnails[id]=value
                        self.noteThumbnail(id)
                    }
                }
            }
        }
    }
    private var lastBrowserReview:(URL,Date)?
    private let browserReviewQueue=DispatchQueue(label:"SSS.browser-review",qos:.userInitiated)
    func openBrowserReview(_ url:URL) {
        if let last=lastBrowserReview,last.0==url,Date().timeIntervalSince(last.1)<2 {return}
        lastBrowserReview=(url,Date())
        // Files may be on a slow/removable drive. Never validate or decode
        // browser-supplied paths on the main/UI or settings queues.
        browserReviewQueue.async {
            guard let pair=BrowserReviewLink(url) else {
                DispatchQueue.main.async {self.showError("Review link is invalid or the two local photo files are unavailable.")}
                return
            }
            DispatchQueue.main.async {
                _=self.queueRawFiles([pair.raw],completion:{
                    guard let owner=self.filmstrip.entries.first(where:{$0.source==pair.raw.standardizedFileURL && $0.virtualCopy==nil})?.id else{return}
                    self.setReference(PhotoReference(source:pair.processed),for:owner)
                })
            }
        }
    }
    func queueRawFiles(_ urls:[URL],completion:(()->Void)?=nil)->Bool {
        let photos=urls.filter(PhotoSource.isPhoto)
        guard !photos.isEmpty else{return false}
        // Read folder defaults on the same utility queue as sidecars so
        // importing from removable or network storage never blocks editing.
        return reopenExports(photos,completion:completion)
    }
    func finishCameraImport(_ urls:[URL], failure:String?) {
        if let failure {
            showError(urls.isEmpty ? failure : failure+" Opened \(urls.count) completed photos.")
        } else if let folder=urls.first?.deletingLastPathComponent() {
            showMessage("Imported \(urls.count) from camera to "+folder.path)
        }
        // A camera original must never resolve to an unrelated export sidecar.
        if !urls.isEmpty { _=reopenExports(urls,cameraOriginals:true) }
    }
    private func reopenExports(_ urls:[URL],cameraOriginals:Bool=false,completion:(()->Void)?=nil)->Bool {
        let known=filmstrip.entries.map(\.source)+urls
        let associated=filmstrip.entries.compactMap {entry -> (URL,URL)? in
            guard let exported=filmstripThumbnails[entry.id]?.exportedURL else{return nil}
            return (exported.standardizedFileURL,entry.source)
        }
        let deviceDates=cameraSync.localCaptureDates
        let archiveRoots=folders.filter{$0.importSelected != true}.map(\.url)
        profileQueue.async {
            let archive=OriginalArchive(roots:archiveRoots)
            var resolved:[(source:URL,imported:ExportedPhotoImport?)]=[]
            var missing:[ExportedPhotoImport]=[]
            var failures:[String]=[]
            for url in urls {
                if cameraOriginals || !ExportedPhotoImport.isExport(url) {
                    resolved.append((url,nil));continue
                }
                let association=ExportedPhotoImport.Association(url)
                if PhotoSource.isRendered(url) && !association.exists {
                    resolved.append((url,nil));continue
                }
                do {
                    let imported=try ExportedPhotoImport(image:url,association:association,meter:{source,preset in try NativePipeline.reopenMeter(source,preset:preset)})
                    let linked=associated.filter{$0.0==imported.image}.map{$0.1}
                    if let source=imported.resolve(known:known,associated:linked,archive:archive) {resolved.append((source,imported))}
                    else {missing.append(imported)}
                } catch {failures.append(url.lastPathComponent+": "+error.localizedDescription)}
            }
            var folderDefaults:[URL:UnsavedSettings]=[:]
            var checkedFolders=Set<URL>()
            for item in resolved where item.imported==nil {
                let folder=item.source.standardizedFileURL.deletingLastPathComponent()
                guard checkedFolders.insert(folder).inserted else{continue}
                do {folderDefaults[folder]=try FolderPhotoDefaults.load(for:item.source)}
                catch {failures.append("Cannot load folder defaults in "+folder.lastPathComponent+": "+error.localizedDescription)}
            }
            let hdrSources=Set(resolved.filter{$0.imported==nil && PhotoSource.isRendered($0.source) && AuxiliaryImage.calibratedHDR($0.source) != nil}.map{$0.source.standardizedFileURL})
            let dates=PhotoCaptureTime().dates(for:resolved.map{$0.source.standardizedFileURL},deviceDates:deviceDates)
            DispatchQueue.main.async {
                var chosen:[(URL,ExportedPhotoImport)]=[]
                for imported in missing {
                    let panel=NSOpenPanel()
                    panel.title="Locate Original Photo"
                    panel.message="Locate "+imported.sourceName+" for "+imported.image.lastPathComponent
                    if let hint=imported.archiveHint {
                        panel.message+="\n"+hint+"\nChoose the original file or its backup folder."
                    }
                    panel.canChooseFiles=true;panel.canChooseDirectories=imported.archiveHint != nil;panel.allowsMultipleSelection=false
                    panel.directoryURL=imported.image.deletingLastPathComponent()
                    if panel.runModal() == .OK,let source=panel.url {
                        chosen.append((source,imported))
                    }
                }
                self.profileQueue.async {
                    for (source,imported) in chosen {
                        let match=source.hasDirectoryPath ? imported.locate(in:OriginalArchive(roots:[source])):(imported.matchesSource(source) ? source:nil)
                        if let match {resolved.append((match,imported))}
                        else {failures.append("The selected file does not match the original "+imported.sourceName+".")}
                    }
                    DispatchQueue.main.async {
                        self.applyReopenedExports(resolved,dates:dates,hdrSources:hdrSources,folderDefaults:folderDefaults,completion:completion)
                        if !failures.isEmpty {self.showError(failures.joined(separator:"\n"))}
                    }
                }
            }
        }
        return true
    }
    private func applyOriginalDefaults(_ added:[FilmstripSession<EditState>.Entry],hdrSources:Set<URL>,folderDefaults:[URL:UnsavedSettings]) {
        let neutral=editState.compressionDefaults
        for entry in added where entry.virtualCopy==nil {
            if let snapshot=folderDefaults[entry.source.deletingLastPathComponent()] {
                var state=FolderPhotoDefaults.state(snapshot)
                if PhotoSource.isRendered(entry.source) {
                    // Explicit folder adjustments apply to rendered images,
                    // keeping SDR images in SDR.
                    let isHDR=hdrSources.contains(entry.source)
                    state.advanced.outputFormat=state.advanced.outputFamily=="AVIF" ? (isHDR ? "avif_pq":"avif_sdr"):(isHDR ? "jpeg_hdr":"jpeg_sdr")
                    state.advanced.syncFavorites(hdrStrength:state.controls.hdr)
                }
                filmstrip.applyImportedState(state,to:entry.id,at:ProcessInfo.processInfo.systemUptime)
            } else if PhotoSource.isRendered(entry.source) {
                var state=neutral
                if hdrSources.contains(entry.source) {state.advanced.outputFormat=state.advanced.outputFamily=="AVIF" ? "avif_pq":"jpeg_hdr";state.advanced.syncFavorites(hdrStrength:state.controls.hdr)}
                filmstrip.applyImportedState(state,to:entry.id,at:ProcessInfo.processInfo.systemUptime)
            }
        }
    }
    private func applyReopenedExports(_ items:[(source:URL,imported:ExportedPhotoImport?)],dates:[URL:Date],hdrSources:Set<URL>,folderDefaults:[URL:UnsavedSettings],completion:(()->Void)?) {
        guard !items.isEmpty else{return}
        // If a RAW is loading, defer the whole import rather than modifying its
        // settings mid-development. The next main-queue check is inexpensive.
        if busy {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.2) {self.applyReopenedExports(items,dates:dates,hdrSources:hdrSources,folderDefaults:folderDefaults,completion:completion)}
            return
        }
        if !showingEntireLibrary || gridVisible {
            scanGeneration=UUID();gridVisible=false;collection = .all;temporarySelection=[];waitingForCamera=nil
        }
        let result=filmstrip.appendVariants(items.map{($0.source,$0.imported?.sidecar.virtualCopy)},initialState:editState,dates:dates)
        indexMissingDates(result.added)
        guard let first=result.ids.first else{return}
        filmstrip.selectOnly(first)
        let originals=Set(items.filter{$0.imported==nil}.map{$0.source.standardizedFileURL})
        applyOriginalDefaults(result.added.filter{originals.contains($0.source)},hdrSources:hdrSources,folderDefaults:folderDefaults)
        for item in items {
            guard let imported=item.imported,
                  let entry=filmstrip.entries.first(where:{$0.source==item.source.standardizedFileURL && $0.virtualCopy?.id==imported.sidecar.virtualCopy?.id}) else{continue}
            let state=imported.state,id=entry.id
            if id==filmstrip.selectedID {
                let before=editState
                restoreEdit(state)
                historyBoundary();recordEdit(before);historyBoundary()
            }
            filmstrip.applyImportedState(state,to:id,at:ProcessInfo.processInfo.systemUptime)
            if imported.useOutputReference { _=filmstrip.setReference(PhotoReference(source:imported.image),for:id) }
            filmstripThumbnails[id,default:FilmstripThumbnail()].exportedURL=imported.image
            filmstripThumbnails[id,default:FilmstripThumbnail()].exportRevision+=1
            filmstripThumbnails[id,default:FilmstripThumbnail()].renderState.restorePreviouslyRendered()
            filmstripThumbnails[id,default:FilmstripThumbnail()].preview=nil
            filmstripThumbnails[id,default:FilmstripThumbnail()].exported=nil
            queueStoredExportThumbnail(id:id,url:imported.image)
            if id != filmstrip.selectedID {queueBackgroundPreview(entry,state:state)}
            else {schedule()}
        }
        selectFilmstrip(first)
        // Older builds may have incorrectly queued the exported image as RAW.
        // Remove that duplicate reference, never the original or exported file.
        for item in items {
            guard let imported=item.imported,
                  let legacy=filmstrip.entries.first(where:{$0.source==imported.image}),
                  legacy.id != filmstrip.selectedID else{continue}
            cancelBackgroundPreview(legacy.id)
            filmstrip.removeInactive(legacy.id)
            filmstripThumbnails.removeValue(forKey:legacy.id)
        }
        for entry in result.added where entry.id != filmstrip.selectedID {queueOriginalThumbnail(entry)}
        if let firstEntry=filmstrip.entry(id:first),
           let selected=items.first(where:{$0.source.standardizedFileURL==firstEntry.source && $0.imported?.sidecar.virtualCopy?.id==firstEntry.virtualCopy?.id})?.imported {
            lastJPEG=selected.image;lastOutput=selected.image.deletingLastPathComponent()
        }
        persistSettings()
        completion?()
    }
    // Old manifests and manually relocated originals have no cached timestamp.
    // Keep startup responsive and publish one reorder after the metadata scan.
    private func indexMissingDates(_ entries:[FilmstripSession<EditState>.Entry]) {
        let urls=entries.compactMap{$0.captureDate==nil ? $0.source:nil}
        guard !urls.isEmpty else{return}
        let deviceDates=cameraSync.localCaptureDates
        availabilityQueue.async {
            let dates=PhotoCaptureTime().dates(for:urls,deviceDates:deviceDates)
            DispatchQueue.main.async {
                self.filmstrip.applyCaptureDates(dates)
                self.persistSettings(deferred:true)
            }
        }
    }
    private func restoreFilmstrip(_ saved:PersistedFilmstrip,requestedURL:URL?) {
        let availableRecords=saved.entries.filter{$0.source.isFileURL && FileManager.default.fileExists(atPath:$0.source.path)}
        let entries=availableRecords.map {record in
            var state=record.state
            state.advanced.migrateCurves()
            state.advanced.syncFavorites(hdrStrength:state.controls.hdr)
            return FilmstripSession<EditState>.Entry(id:record.id,source:record.source.standardizedFileURL,
                state:state,opened:record.opened,disposition:record.disposition ?? .unmarked,virtualCopy:record.virtualCopy,reference:record.reference,referencePaneEnabled:record.referencePaneEnabled,captureDate:record.captureDate)
        }
        filmstrip.restoreEntries(entries)
        indexMissingDates(entries)
        for record in availableRecords {
            var thumbnail=FilmstripThumbnail()
            if record.rendered {thumbnail.renderState.restorePreviouslyRendered()}
            thumbnail.exportedURL=record.exportedURL
            filmstripThumbnails[record.id]=thumbnail
        }
        let available=filmstrip.entries
        if let requestedURL=requestedURL {_=queueRawFiles([requestedURL])}
        else if let preferred=available.first(where:{$0.id==saved.selectedID}) ?? available.first {
            selectFilmstrip(preferred.id)
        }
        else {UserDefaults.standard.removeObject(forKey:"lastRaw")}
        scheduleViewport()

    }
    /// Check source references off the main queue; no files are deleted.
    func checkMissingPhotos() {
        guard !thumbnailMotion else{return}
        if !busy,!exporting,!pendingCarouselRemovals.isEmpty {
            let pending=pendingCarouselRemovals
            pendingCarouselRemovals.removeAll()
            removeCarouselPhotos(pending,undoable:true)
        }
        if !busy,!exporting,pendingCarouselRedo {pendingCarouselRedo=false;redo()}
        guard !checkingAvailability,!busy,!exporting,!filmstrip.entries.isEmpty else{return}
        checkingAvailability=true
        let sources=filmstrip.entries.map{($0.id,$0.source)}
        availabilityQueue.async {
            let missing=Set(sources.filter{!FileManager.default.fileExists(atPath:$0.1.path)}.map{$0.0})
            DispatchQueue.main.async {
                self.checkingAvailability=false
                if !self.thumbnailMotion {self.removeCarouselPhotos(missing)}
            }
        }
    }
    func setDisposition(_ mark:PhotoDisposition) {
        if filmstrip.setDisposition(mark) {persistSettings()}
    }
    private var confirmingCarouselRemoval=false
    func removeSelectedPhotos() {
        let selected=filmstrip.selectedIDs
        guard !selected.isEmpty,!confirmingCarouselRemoval,
              let window=NSApp.keyWindow,window.attachedSheet==nil else{return}
        confirmingCarouselRemoval=true
        let alert=NSAlert()
        alert.messageText=selected.count==1 ? "Remove selected photo?":"Remove \(selected.count) selected photos?"
        alert.informativeText="Remove the selection from the carousel and keep the original files. You can undo the removal."
        alert.addButton(withTitle:"Remove").hasDestructiveAction=true
        let cancel=alert.addButton(withTitle:"Cancel")
        alert.buttons[0].keyEquivalent=""
        cancel.keyEquivalent="\r"
        alert.beginSheetModal(for:window) { [weak self] response in
            guard let self=self else{return}
            self.confirmingCarouselRemoval=false
            guard response == .alertFirstButtonReturn else{return}
            if self.busy || self.exporting {
                self.pendingCarouselRemovals.formUnion(selected)
                self.publishHistoryAvailability()
            } else {
                self.removeCarouselPhotos(selected,undoable:true)
            }
        }
    }
    private func captureCarouselRemoval(_ ids:Set<UUID>,at time:TimeInterval)->CarouselRemoval? {
        guard let removal=filmstrip.captureRemoval(ids,activeState:editState,activeHistory:history) else{return nil}
        var assets:[UUID:RemovedPhotoAssets]=[:]
        // Preserve instant preview reuse for the recently removed photos,
        // with a bounded compressed-data budget per undo action.
        var remaining=16*1024*1024
        let ordered=removal.entries.sorted{a,b in
            (a.id==removal.active ? 0:1)<(b.id==removal.active ? 0:1)
        }
        for entry in ordered {
            let id=entry.id
            let original=previewCache.original(id),render=previewCache.latest(id)
            let cost=(original?.byteCost ?? 0)+(render?.byteCost ?? 0)
            let keep=cost<=remaining
            if keep {remaining-=cost}
            var thumbnail=filmstripThumbnails[id]
            if let bytes=thumbnail?.byteCost,bytes<=remaining {remaining-=bytes} else {thumbnail?.evictImages()}
            assets[id]=RemovedPhotoAssets(thumbnail:thumbnail,original:keep ? original:nil,render:keep ? render:nil)
        }
        return CarouselRemoval(time:time,removal:removal,assets:assets)
    }
    private func removeCarouselPhotos(_ candidates:Set<UUID>,undoable:Bool=false,redoTime:TimeInterval?=nil) {
        guard !busy,!exporting else{return}
        let missing=Set(filmstrip.entries.filter{candidates.contains($0.id)}.map(\.id))
        guard !missing.isEmpty else{return}
        if undoable {
            historyBoundary()
            if redoTime==nil {
                history.discardRedo()
                carouselRedo.removeAll();pendingCarouselRedo=false
            }
            if let action=captureCarouselRemoval(missing,at:redoTime ?? ProcessInfo.processInfo.systemUptime) {
                carouselUndo.append(action)
                if carouselUndo.count>20 {carouselUndo.removeFirst(carouselUndo.count-20)}
            }
        }
        let activeRemoved=filmstrip.selectedID.map{missing.contains($0)} ?? false
        let oldOrder=activeRemoved ? collectionIDs:[]
        let oldIndex=filmstrip.selectedID.flatMap{oldOrder.firstIndex(of:$0)} ?? 0
        if activeRemoved {clearSliderDraft()}
        if undoable,case .folder(let folder)=collection,let index=folders.firstIndex(where:{$0.url==folder}) {
            let originals=filmstrip.entries.filter{missing.contains($0.id) && $0.virtualCopy==nil}.map(\.source)
            folders[index].selected.subtract(originals)
            saveFolders()
        }
        if undoable,collection.driveRoot != nil {
            temporarySelection.subtract(filmstrip.entries.filter{missing.contains($0.id) && $0.virtualCopy==nil}.map(\.source))
        }
        if undoable,collection == .camera {
            cameraSync.setMembership(Set(filmstrip.entries.filter{missing.contains($0.id) && $0.virtualCopy==nil}.map(\.source)),included:false)
        }
        if !undoable {
            cameraSync.missingCopies(Set(filmstrip.entries.filter{missing.contains($0.id)}.map(\.source)))
        }
        _=filmstrip.remove(missing)
        for id in missing {
            cancelBackgroundPreview(id)
            previewCache.remove(id);thumbnailBudget.remove(id)
            originalJobs.removeValue(forKey:id);originalOrder.removeAll{$0==id}
            filmstripThumbnails.removeValue(forKey:id)
        }
        if let pending=pendingFilmstripSelection,missing.contains(pending) {pendingFilmstripSelection=nil}
        if let provisional=switchPreview,missing.contains(provisional.owner) {finishSwitchPreview(for:provisional.owner)}
        if activeRemoved {
            previewCache.pin(nil)
            cancelCropEditor()
            invalidateEstimate();previewGate.invalidateSource();loaded=false;ready=false
            photo=nil;liveSDRPhoto=nil;originalPhoto=nil;comparisonPhoto=nil;sourceURL=nil;beginAdjustmentPreview();cancelComparison()
            rawWidth=0;rawHeight=0;originalBytes=0;outputSizes=[:];sizesExact=false;sizesPending=false
            rawDevelopmentMS=nil;rawDevelopmentCached=false;previewMS=nil;previewEncodeMS=nil;previewFormat=""
            history=EditHistory<EditState>();publishHistoryAvailability()
            name="No photo selected";status="Drop file here"
            UserDefaults.standard.removeObject(forKey:"lastRaw")
            let remaining=collectionIDs
            if !remaining.isEmpty {
                let index=oldOrder.prefix(oldIndex).filter{!missing.contains($0)}.count
                openCarouselItem(remaining[min(index,remaining.count-1)])
            }
            else if !showingEntireLibrary {gridVisible=true}
        }
        publishHistoryAvailability()
        persistSettings()
        scheduleViewport()
    }
    private func restoreCarouselRemoval(_ action:CarouselRemoval)->Bool {
        let available=Set(action.removal.entries.filter{FileManager.default.fileExists(atPath:$0.source.path)}.map(\.id))
        let result=filmstrip.restoreRemoval(action.removal,available:available)
        guard !result.restored.isEmpty else{return false}
        carouselRedo.append(action)
        for id in result.restored {
            let assets=action.assets[id]
            if let original=assets?.original {previewCache.storeOriginal(original,for:id)}
            if let render=assets?.render {previewCache.store(render,for:id)}
            var thumbnail=assets?.thumbnail ?? FilmstripThumbnail()
            // A response from a removed in-flight job must not complete a
            // newly restored entry using the old revision.
            if thumbnail.renderState.phase == .rendering || thumbnail.renderState.phase == .pending {
                thumbnail.renderState.queue()
            }
            thumbnail.renderState.exportActivity=nil
            filmstripThumbnails[id]=thumbnail
        }
        if case .folder(let folder)=collection,let index=folders.firstIndex(where:{$0.url==folder}) {
            folders[index].selected.formUnion(action.removal.entries.filter{result.restored.contains($0.id) && $0.source.deletingLastPathComponent()==folder}.map(\.source))
            saveFolders()
        }
        if collection.driveRoot != nil {
            temporarySelection.formUnion(action.removal.entries.filter{result.restored.contains($0.id) && folderFiles.contains($0.source)}.map(\.source))
        }
        if collection == .camera {
            cameraSync.setMembership(Set(action.removal.entries.filter{result.restored.contains($0.id)}.map(\.source)),included:true)
        }
        if !showingEntireLibrary,!filmstrip.selectedIDs.isSubset(of:Set(collectionIDs)) {
            gridVisible=false;collection = .all;temporarySelection=[];waitingForCamera=nil;scanGeneration=UUID()
        }
        if let preferred=result.preferred {selectFilmstrip(preferred,preserveSelection:true)}
        for entry in filmstrip.entries where result.restored.contains(entry.id) && entry.id != filmstrip.selectedID && entry.id != result.preferred {
            if filmstripThumbnails[entry.id]?.original==nil {queueOriginalThumbnail(entry)}
            if entry.opened {queueBackgroundPreview(entry,state:entry.state)}
        }
        publishHistoryAvailability()
        persistSettings()
        return true
    }
    var canDuplicatePhotos:Bool {
        !busy && !exporting && !cropEditing && !imageFullscreen && !filmstrip.selectedIDs.isEmpty
    }
    func duplicateSelectedPhotos() {
        guard canDuplicatePhotos else{return}
        let active=filmstrip.selectedID
        let copies=filmstrip.duplicateSelected(activeState:editState)
        guard let preferred=copies.first(where:{$0.original.id==active})?.copy.id ?? copies.first?.copy.id else{return}
        historyBoundary();history.discardRedo();carouselRedo.removeAll();pendingCarouselRedo=false
        for pair in copies {
            let id=pair.copy.id,originalID=pair.original.id
            // Encoded proxy bytes and immutable NSImages can be shared. The
            // copy gets independent cache slots and never an exported file.
            var thumbnail=FilmstripThumbnail()
            thumbnail.original=filmstripThumbnails[originalID]?.original
            if let original=previewCache.original(originalID) {previewCache.storeOriginal(original,for:id)}
            if let render=previewCache.matching(originalID,key:renderKey(source:pair.copy.source,state:pair.copy.state)) {
                previewCache.store(render,for:id)
                thumbnail.preview=filmstripThumbnails[originalID]?.preview
                thumbnail.renderState.restorePreviouslyRendered()
            }
            filmstripThumbnails[id]=thumbnail
            if let render=previewCache.matching(id,key:renderKey(source:pair.copy.source,state:pair.copy.state)) {queueCachedThumbnail(render,for:id)}
        }
        // Select only one copy, so edits cannot accidentally affect the originals.
        selectFilmstrip(preferred)
        for pair in copies where pair.copy.id != preferred {
            if filmstripThumbnails[pair.copy.id]?.original==nil {queueOriginalThumbnail(pair.copy)}
            if filmstripThumbnails[pair.copy.id]?.preview==nil {queueBackgroundPreview(pair.copy,state:pair.copy.state)}
        }
        publishHistoryAvailability()
        persistSettings()
    }
    func reference(for id:UUID?)->PhotoReference? {
        filmstrip.entry(id:id)?.reference
    }
    func referenceVisible(for id:UUID?)->Bool {
        filmstrip.entry(id:id)?.showsReference ?? false
    }
    func setReferenceVisibility(_ visible:Bool,for id:UUID) {
        if filmstrip.setReferenceVisibility(visible,for:id) {persistSettings()}
    }
    func setReference(_ reference:PhotoReference?,for id:UUID) {
        if filmstrip.setReference(reference,for:id) {persistSettings()}
    }
    func selectAllPhotos() {
        if gridVisible {selectGrid(true);return}
        if waitingForCamera==nil {filmstrip.selectAll(in:showingEntireLibrary ? nil:collectionIDs)}
    }
    func switchPhoto(_ direction:Int,extending:Bool=false) {
        let ids=collectionIDs
        let next=filmstripCenterID.flatMap{ids.firstIndex(of:$0)}.map{$0+direction} ?? 0
        guard ids.indices.contains(next) else{return}
        let id=ids[next]
        if !extending {openCarouselItem(id);return}
        if collection == .camera,cameraSync.indices[id] != nil {
            // Keep the current selection until the requested copy is registered.
            waitingForCamera=id
            extendingCameraRange=true
            cameraSync.prioritize(id)
            markFilmstripPresentation(urgent:true)
            return
        }
        waitingForCamera=nil
        selectFilmstrip(id,range:true,extending:true)
    }
    func selectFilmstripFromUser(_ id:UUID,selection:FilmstripClickSelection) {
        // Clicking a thumbnail must leave editable slider text fields so
        // Cmd+C / Cmd+V are routed to photo settings, not stale text.
        let responder=NSApp.keyWindow?.firstResponder
        if (responder as? NSTextView)?.isEditable==true || responder is GraphTrackingView {
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
        switch selection {
        case .replace:selectFilmstrip(id)
        case .range:selectFilmstrip(id,range:true)
        case .toggle:
            flushScrollAdjustment?();finishSliderDraft()
            guard let target=filmstrip.toggleSelection(id,active:filmstripCenterID) else{return}
            selectFilmstrip(target,preserveSelection:true)
        }
    }
    func selectFilmstrip(_ id:UUID,preserveSelection:Bool=false,range:Bool=false,extending:Bool=false) {
        flushScrollAdjustment?();finishSliderDraft()
        guard let entry=filmstrip.entry(id:id) else{return}
        if !FileManager.default.fileExists(atPath:entry.source.path) {removeCarouselPhotos([id]);return}
        if !preserveSelection {
            if range {filmstrip.selectRange(to:id,in:collectionIDs,extending:extending)} else {filmstrip.selectOnly(id)}
        }
        if id != filmstrip.selectedID || busy || !ready {prepareSwitchPreview(entry)}
        if busy {
            pendingFilmstripSelection=id == filmstrip.selectedID ? nil:id
            return
        }
        pendingFilmstripSelection=nil
        if id==filmstrip.selectedID {
            if !ready,let entry=filmstrip.entry(id:id) {load(entry.source)}
            return
        }
        let previous=filmstrip.selectedID
        let before=editState
        guard let entry=filmstrip.select(id,storing:before,history:history) else{return}
        if let previous=previous,let old=filmstrip.entry(id:previous),
           filmstripThumbnails[previous]?.renderState.phase != .complete {
            queueBackgroundPreview(old,state:before)
        }
        cancelBackgroundPreview(id)
        loaded=false;invalidateEstimate();previewGate.invalidateSource()
        history=entry.history
        if previous != nil || entry.state != before {restoreEdit(entry.state)}
        else {publishHistoryAvailability()}
        load(entry.source)
        scheduleViewport()
        persistSettings()
    }
    private func selectPendingFilmstrip()->Bool {
        guard let id=pendingFilmstripSelection else{return false}
        pendingFilmstripSelection=nil
        guard id != filmstrip.selectedID else{return false}
        selectFilmstrip(id,preserveSelection:true)
        return true
    }
    private var history=EditHistory<EditState>()
    @Published private(set) var canUndo=false
    @Published private(set) var canRedo=false
    @Published private(set) var editTouched=false
    @Published private(set) var curvesTouched=false
    @Published var historyRevision=0
    private var historyEnabled=false
    private var applyingHistory=false
    private var historyMonitor:Any?
    private var editState:EditState {EditState(controls:controls,advanced:advanced,profile:activeSavedProfile,editTouched:editTouched,curvesTouched:curvesTouched)}
    private func publishHistoryAvailability() {
        let undo=history.canUndo || !carouselUndo.isEmpty || !pendingCarouselRemovals.isEmpty
        let redo=history.canRedo || !carouselRedo.isEmpty
        if canUndo != undo {canUndo=undo}
        if canRedo != redo {canRedo=redo}
    }
    private func markTouched(_ before:EditState) {
        guard historyEnabled && !applyingHistory else{return}
        if !editTouched && (!controls.editMatches(before.controls) || !advanced.editMatches(before.advanced)) {editTouched=true}
        if !curvesTouched && !advanced.curvesMatch(before.advanced) {curvesTouched=true}
    }
    var flushScrollAdjustment:(()->Void)?
    func historyBoundary() {flushScrollAdjustment?();finishSliderDraft();history.boundary()}
    private func recordEdit(_ before:EditState) {
        guard historyEnabled && !applyingHistory,before != editState else{return}
        carouselRedo.removeAll();pendingCarouselRedo=false
        history.record(before,after:editState,at:ProcessInfo.processInfo.systemUptime,tracking:NSEvent.pressedMouseButtons & 1 != 0)
        publishHistoryAvailability()
    }
    private func atomicEdit(replaceSelected:Bool=false,transformSelected:((EditState)->EditState)?=nil,_ action:()->Void) {
        finishSliderDraft()
        let before=editState
        historyBoundary();applyingHistory=true
        action()
        applyingHistory=false;recordEdit(before);historyBoundary()
        syncSelectedEdits(before:before,after:editState,replace:replaceSelected,transform:transformSelected)
        persistSettings()
    }
    private func restoreEdit(_ state:EditState) {
        applyingHistory=true
        controls=state.controls;advanced=state.advanced
        activeSavedProfile=state.profile
        editTouched=state.editTouched;curvesTouched=state.curvesTouched
        if let id=state.profile {UserDefaults.standard.set(id.uuidString,forKey:"savedProfileID")}
        else {UserDefaults.standard.removeObject(forKey:"savedProfileID")}
        applyingHistory=false;historyRevision+=1;publishHistoryAvailability();persistSettings()
    }
    func undo() {
        finishSliderDraft()
        if !pendingCarouselRemovals.isEmpty {
            pendingCarouselRemovals.removeAll();publishHistoryAvailability();return
        }
        pendingCarouselRedo=false
        while HistoryOrdering.preferCarouselUndo(removal:carouselUndo.last?.time,edit:history.undoTime) {
            guard let action=carouselUndo.popLast() else{break}
            if restoreCarouselRemoval(action) {return}
        }
        if let state=history.undo(current:editState) {restoreEdit(state)}
        publishHistoryAvailability()
    }
    func redo() {
        finishSliderDraft()
        if HistoryOrdering.preferCarouselRedo(removal:carouselRedo.last?.time,edit:history.redoTime) {
            if busy || exporting {pendingCarouselRedo=true;return}
            guard let action=carouselRedo.popLast() else{return}
            removeCarouselPhotos(action.removal.ids,undoable:true,redoTime:action.time)
            publishHistoryAvailability()
            return
        }
        if let state=history.redo(current:editState) {restoreEdit(state)}
        publishHistoryAvailability()
    }
    func installHistoryMonitor() {
        guard historyMonitor==nil else{return}
        historyMonitor=NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.leftMouseDown]) { [weak self] event in
            guard !StaticCarouselWindow.owns(event),let self=self,NSApp.modalWindow==nil,NSApp.keyWindow?.attachedSheet==nil,NSApp.keyWindow?.sheetParent==nil else{return event}
            if event.type == .leftMouseDown {self.historyBoundary();return event}
            if event.type == .keyDown {
                self.flushScrollAdjustment?()
                let modifiers=event.modifierFlags.intersection([.command,.shift,.option,.control])
                if modifiers.isEmpty,let mark=PhotoDisposition.shortcut(event.charactersIgnoringModifiers),
                   !self.filmstrip.selectedIDs.isEmpty {
                    if let responder=NSApp.keyWindow?.firstResponder as? NSTextView,responder.isEditable{return event}
                    if !event.isARepeat {self.setDisposition(mark)}
                    return nil
                }
                if modifiers == .command,event.charactersIgnoringModifiers?.lowercased()=="d",self.canDuplicatePhotos {
                    if let responder=NSApp.keyWindow?.firstResponder as? NSTextView,responder.isEditable{return event}
                    if !event.isARepeat {self.duplicateSelectedPhotos()}
                    return nil
                }
                if let direction=PhotoNavigationKeys.direction(keyCode:event.keyCode,modifiers:modifiers),
                   self.gridVisible || self.collection == .camera || !self.filmstrip.entries.isEmpty {
                    let responder=NSApp.keyWindow?.firstResponder
                    if (responder as? NSTextView)?.isEditable==true {return event}
                    if modifiers == .shift {
                        guard !self.cropEditing,(responder as? GraphTrackingView)?.hasPointSelection != true else{return event}
                        if self.gridVisible {self.extendGridSelection(direction)}
                        else {self.switchPhoto(direction,extending:true)}
                    } else {self.switchPhoto(direction)}
                    return nil
                }
                if (event.keyCode==51 || event.keyCode==117),modifiers.isEmpty || modifiers == .command {
                    let responder=NSApp.keyWindow?.firstResponder
                    if (responder as? NSTextView)?.isEditable==true {return event}
                    if let graph=responder as? GraphTrackingView,graph.hasPointSelection {
                        if !event.isARepeat {graph.deleteSelection?()}
                        return nil
                    }
                    if !self.filmstrip.selectedIDs.isEmpty {
                        if !event.isARepeat {self.removeSelectedPhotos()}
                        return nil
                    }
                }
                if self.cropEditing,CropKeyCommands.isApply(keyCode:event.keyCode,modifiers:modifiers,
                    editingText:(NSApp.keyWindow?.firstResponder as? NSTextView)?.isEditable==true) {
                    if !event.isARepeat {self.cropApplyAction?()}
                    return nil
                }
                if event.keyCode==53,modifiers.isEmpty,self.cropEditing {
                    if !event.isARepeat {self.cancelCropEditor()}
                    return nil
                }
                if event.keyCode==53,modifiers.isEmpty,self.imageFullscreen {
                    if !event.isARepeat {self.exitImageFullscreen()}
                    return nil
                }
                // Accept both physical Shift+= and unshifted Cmd+=.
                if modifiers == .command || modifiers == [.command,.shift],
                   let key=event.charactersIgnoringModifiers,
                   key=="+" || key=="=" || (key=="-" && modifiers == .command),
                   self.canStepZoom,event.window===NSApp.keyWindow,
                   self.gridVisible || self.previewZoom.view?.window===event.window {
                    self.stepZoom(inward:key != "-")
                    return nil
                }
                if event.charactersIgnoringModifiers?.lowercased()=="x",modifiers == .command,
                   self.photo != nil, self.previewZoom.view?.window===NSApp.keyWindow {
                    if !self.imageFullscreen,let responder=NSApp.keyWindow?.firstResponder as? NSTextView,responder.isEditable{return event}
                    if !event.isARepeat {self.toggleImageFullscreen()}
                    return nil
                }
                if modifiers == .command || modifiers == [.command,.shift],
                   let key=event.charactersIgnoringModifiers?.lowercased(),
                   ["c","v"].contains(key),!self.filmstrip.entries.isEmpty {
                    if let responder=NSApp.keyWindow?.firstResponder as? NSTextView,responder.isEditable{return event}
                    if key=="c" && modifiers == .command {self.copyPhotoSettings();return nil}
                    if key=="v" {self.pastePhotoSettings(mergeOnly:modifiers.contains(.shift));return nil}
                }
                if event.charactersIgnoringModifiers?.lowercased()=="a",modifiers == .command,
                   self.gridVisible || !self.filmstrip.entries.isEmpty {
                    if let responder=NSApp.keyWindow?.firstResponder as? NSTextView,responder.isEditable{return event}
                    self.selectAllPhotos();return nil
                }
                if event.charactersIgnoringModifiers?.lowercased()=="z",modifiers == .command || modifiers == [.command,.shift] {
                    if let responder=NSApp.keyWindow?.firstResponder as? NSTextView,responder.isEditable{return event}
                    if modifiers.contains(.shift) {self.redo()} else {self.undo()}
                    return nil
                }
                if !event.isARepeat {self.historyBoundary()}
            }
            return event
        }
    }
    func removeHistoryMonitor() {
        if let monitor=historyMonitor {NSEvent.removeMonitor(monitor);historyMonitor=nil}
    }
    @Published var savedProfiles:[SavedSettings]=[]
    private var profileLocations:[UUID:URL]=[:]
    @Published var activeSavedProfile:UUID?
    private(set) var lastUnsaved:UnsavedSettings?
    @Published var savingProfile=false
    var profileFolder:URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/SS Photo Lab/Saved Settings",isDirectory:true)
    }
    private var selectedPreset:SavedSettings? {
        if activeSavedProfile==SavedSettings.defaultID || activeSavedProfile==nil {return .neutral}
        return savedProfiles.first(where:{$0.id==activeSavedProfile}) ??
            (activeSavedProfile==SavedSettings.learnedID ? .learned:nil)
    }
    var selectedProfileName:String {
        if activeSavedProfile==UnsavedSettings.selectionID {return UnsavedSettings.name}
        return selectedPreset?.name ?? "Save Settings"
    }
    var activeProfileName:String {
        if activeSavedProfile==UnsavedSettings.selectionID {return UnsavedSettings.name}
        guard let p=selectedPreset else{return "Custom settings"}
        let saved=UnsavedSettings(controls:p.controls,advanced:p.advanced,editTouched:false,curvesTouched:false)
        return saved.matches(controls:controls,advanced:advanced) ? p.name:p.name+" · modified"
    }
    private func rememberUnsaved() {
        if activeSavedProfile != UnsavedSettings.selectionID,
           let preset=selectedPreset,
           UnsavedSettings(controls:preset.controls,advanced:preset.advanced,editTouched:false,curvesTouched:false).matches(controls:controls,advanced:advanced) {return}
        let snapshot=UnsavedSettings(controls:controls,advanced:advanced,editTouched:editTouched,curvesTouched:curvesTouched)
        if lastUnsaved != snapshot {lastUnsaved=snapshot}
    }
    func loadLastUnsaved() {
        guard let snapshot=lastUnsaved else{return}
        atomicEdit {
            controls=snapshot.controls;advanced=snapshot.advanced
            activeSavedProfile=UnsavedSettings.selectionID
            editTouched=snapshot.editTouched;curvesTouched=snapshot.curvesTouched
            UserDefaults.standard.set(UnsavedSettings.selectionID.uuidString,forKey:"savedProfileID")
        }
        showMessage("Loaded "+UnsavedSettings.name)
    }
    func loadLibrary() {
        do {
            let fm=FileManager.default
            try fm.createDirectory(at:profileFolder,withIntermediateDirectories:true)
            let dirs=try fm.contentsOfDirectory(at:profileFolder,includingPropertiesForKeys:nil,options:[.skipsHiddenFiles])
            var profiles:[SavedSettings]=[]
            for dir in dirs {
                if let data=try? Data(contentsOf:dir.appendingPathComponent("settings.json")),var item=try? JSONDecoder().decode(SavedSettings.self,from:data) {
                    item.advanced.migrateCurves()
                    if item.id==SavedSettings.defaultID || item.id==SavedSettings.learnedID {
                        item.advanced.autoBright=AdvancedSettings.defaultAutoBright
                    }
                    profiles.append(item)
                    profileLocations[item.id]=dir
                }
            }
            profiles.sort{$0.created<$1.created}
            savedProfiles=profiles
            activeSavedProfile=UserDefaults.standard.string(forKey:"savedProfileID").flatMap(UUID.init(uuidString:))
            ensureBuiltIns([.learned,.neutral])
        } catch { self.showError("Cannot open saved settings: "+error.localizedDescription) }
    }
    private func ensureBuiltIns(_ items:[SavedSettings]) {
        guard let candidate=items.first else{return}
        let remaining=Array(items.dropFirst())
        let next={ [weak self] in self?.ensureBuiltIns(remaining) }
        let fm=FileManager.default
        if let existing=savedProfiles.first(where:{$0.id==candidate.id}) {
            let folder=profileLocations[existing.id] ?? profileFolder.appendingPathComponent(existing.folderName)
            if !fm.fileExists(atPath:folder.appendingPathComponent("PIPELINE_PRESET.json").path) {
                compileProfile(existing,folder:folder,select:false,insert:false,completion:{next()})
            } else {next()}
        } else {
            saveProfile(candidate,select:false,completion:{next()})
        }
    }
    func loadProfile(_ profile:SavedSettings) {
        var a=profile.advanced;a.migrateCurves();a.syncFavorites(hdrStrength:profile.controls.hdr)
        atomicEdit(replaceSelected:true) {
            controls=profile.controls;advanced=a
            activeSavedProfile=profile.id
            editTouched=false;curvesTouched=false
            UserDefaults.standard.set(profile.id.uuidString,forKey:"savedProfileID")
        }
        showMessage("Loaded "+profile.name)
    }
    func importSettings(from url:URL) {
        guard !busy && !exporting else{return}
        let isDirectory=(try? url.resourceValues(forKeys:[.isDirectoryKey]).isDirectory)==true
        let settingsURL=isDirectory ? url.appendingPathComponent("settings.json"):url
        let targetID=filmstrip.selectedID
        profileQueue.async {
            do {
                let data=try EmbeddedRecipe.settingsData(settingsURL)
                if PhotoSource.isRendered(settingsURL) || settingsURL.lastPathComponent.lowercased().hasSuffix(".photolab.json") || settingsURL.lastPathComponent.lowercased().hasSuffix(".sss.json") {
                    let snapshot=try FolderPhotoDefaults.decode(data)
                    DispatchQueue.main.async {
                        guard !self.busy && !self.exporting,self.filmstrip.selectedID==targetID else{return}
                        self.atomicEdit(replaceSelected:true) {
                            self.controls=snapshot.controls;self.advanced=snapshot.advanced
                            self.activeSavedProfile=UnsavedSettings.selectionID
                            self.editTouched=snapshot.editTouched;self.curvesTouched=snapshot.curvesTouched
                            UserDefaults.standard.set(UnsavedSettings.selectionID.uuidString,forKey:"savedProfileID")
                        }
                        self.historyRevision+=1
                        self.showMessage("Loaded settings from "+settingsURL.lastPathComponent)
                    }
                } else {
                    let legacy=try JSONDecoder().decode(SavedSettings.self,from:data)
                    DispatchQueue.main.async {
                        guard !self.busy && !self.exporting,self.filmstrip.selectedID==targetID else{return}
                        self.loadProfile(legacy);self.historyRevision+=1
                    }
                }
            } catch {DispatchQueue.main.async {self.showError("Cannot load settings: "+error.localizedDescription)}}
        }
    }
    func saveFolderDefaults() {
        guard ready,!busy,!exporting,!cropEditing,let source=sourceURL else{return}
        flushScrollAdjustment?();finishSliderDraft()
        let snapshot=UnsavedSettings(controls:controls,advanced:advanced,editTouched:editTouched,curvesTouched:curvesTouched)
        let file=FolderPhotoDefaults.url(for:source)
        let alert=NSAlert()
        alert.messageText="Save Folder Defaults?"
        alert.informativeText="Save the current settings as .sss/default.sss.json for new photos in "+source.deletingLastPathComponent().lastPathComponent+". Existing photo edits will not change."
        alert.addButton(withTitle:"Save");alert.addButton(withTitle:"Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else{return}
        profileQueue.async {
            do {
                let fm=FileManager.default,folder=file.deletingLastPathComponent()
                if !fm.fileExists(atPath:folder.path) {try fm.createDirectory(at:folder,withIntermediateDirectories:false)}
                let info=try folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
                guard info.isDirectory==true,info.isSymbolicLink != true else{throw CocoaError(.fileWriteInvalidFileName)}
                let pipeline=NativePipeline.preset(settings:snapshot.controls.dictionary,advanced:snapshot.advanced.dictionary,baseline:try NativePipeline.loadBaseline())
                let editor=try JSONSerialization.jsonObject(with:JSONEncoder().encode(snapshot))
                let data=try JSONSerialization.data(withJSONObject:["editor_settings":editor,"pipeline_preset":pipeline],options:[.prettyPrinted,.sortedKeys])
                if fm.fileExists(atPath:file.path) || (try? fm.destinationOfSymbolicLink(atPath:file.path)) != nil {
                    let info=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
                    guard info.isRegularFile==true,info.isSymbolicLink != true else{throw CocoaError(.fileWriteInvalidFileName)}
                    DispatchQueue.main.async {
                        let replace=NSAlert()
                        replace.messageText="Replace Existing Folder Defaults?"
                        replace.informativeText="Only default.sss.json will be replaced. Individual photo settings are unchanged."
                        replace.addButton(withTitle:"Replace");replace.addButton(withTitle:"Cancel")
                        guard replace.runModal() == .alertFirstButtonReturn else{return}
                        self.profileQueue.async {
                            do {try data.write(to:file,options:.atomic);DispatchQueue.main.async{self.showMessage("Saved to "+file.path)}}
                            catch {DispatchQueue.main.async{self.showError("Cannot save folder defaults: "+error.localizedDescription)}}
                        }
                    }
                } else {
                    try data.write(to:file,options:.withoutOverwriting)
                    DispatchQueue.main.async{self.showMessage("Saved to "+file.path)}
                }
            } catch {DispatchQueue.main.async{self.showError("Cannot save folder defaults: "+error.localizedDescription)}}
        }
    }
    func openSettings() {
        guard !busy && !exporting else{return}
        let panel=NSOpenPanel()
        panel.title="Load Storage Saver Studio Settings"
        panel.message="Choose a Studio JPEG or AVIF, a .sss.json sidecar or folder default, or legacy .photolab settings."
        panel.showsHiddenFiles=true
        panel.canChooseFiles=true;panel.canChooseDirectories=true;panel.allowsMultipleSelection=false
        panel.allowedContentTypes=[.json,.directory,.jpeg]+[UTType(filenameExtension:"avif")].compactMap{$0}
        if panel.runModal() == .OK,let url=panel.url {importSettings(from:url)}
    }
    func saveProfile(_ item:SavedSettings,select:Bool,destination:URL?=nil,completion:(()->Void)?=nil) {
        guard !savingProfile else{return}
        do {
            let fm=FileManager.default
            let canonical=profileFolder.appendingPathComponent(item.folderName,isDirectory:true)
            let dir=destination ?? canonical
            guard !fm.fileExists(atPath:dir.path) else {
                showError("Choose a new settings folder name. Existing files and folders are not overwritten.")
                return
            }
            try fm.createDirectory(at:dir,withIntermediateDirectories:false)
            let parent=dir.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
            let library=profileFolder.resolvingSymlinksInPath().standardizedFileURL
            // Keep presets saved elsewhere in the local library as well, so
            // the dropdown survives restarts and unavailable external volumes.
            let libraryCopy=parent != library || dir.lastPathComponent.hasPrefix(".") ? canonical:nil
            compileProfile(item,folder:dir,select:select,insert:true,libraryCopy:libraryCopy,completion:completion)
        } catch {self.showError("Cannot save profile: "+error.localizedDescription)}
    }
    func compileProfile(_ item:SavedSettings,folder:URL,select:Bool,insert:Bool,libraryCopy:URL?=nil,completion:(()->Void)?=nil) {
        savingProfile=true
        profileQueue.async {
            do {
                let worker=try Worker(quality:.utility)
                _=try worker.request(["op":"save_profile","settings":item.controls.dictionary,
                    "advanced":item.advanced.dictionary,"destination":folder.appendingPathComponent("PIPELINE_PRESET.json").path,"name":item.name])
                if insert {
                    let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
                    try encoder.encode(item).write(to:folder.appendingPathComponent("settings.json"),options:[.atomic])
                    if let libraryCopy=libraryCopy {try FileManager.default.copyItem(at:folder,to:libraryCopy)}
                }
                DispatchQueue.main.async {
                    if insert {self.savedProfiles.append(item);self.savedProfiles.sort{$0.created<$1.created}}
                    if select {
                        self.activeSavedProfile=item.id;UserDefaults.standard.set(item.id.uuidString,forKey:"savedProfileID")
                        // A successfully saved snapshot is no longer unsaved.
                        if self.lastUnsaved?.matches(controls:item.controls,advanced:item.advanced)==true {self.lastUnsaved=nil}
                        if self.controls.editMatches(item.controls) && self.advanced.editMatches(item.advanced) {self.editTouched=false}
                        if self.advanced.curvesMatch(item.advanced) {self.curvesTouched=false}
                        self.persistSettings()
                    }
                    self.savingProfile=false
                    if select {self.showMessage("Saved to "+folder.path)}
                    completion?()
                }
            } catch {DispatchQueue.main.async {self.savingProfile=false;self.showError("Cannot save settings: "+error.localizedDescription)}}
        }
    }
    func showProfileFolder() {
        NSWorkspace.shared.open(profileFolder)
    }
    private var filmstripPersistenceEnabled=true
    private lazy var settingsWriter=SettingsWriter(filmstripURL:PersistedFilmstrip.localURL,onFilmstripError:{[weak self] error in
        DispatchQueue.main.async {self?.showError("Cannot remember carousel: "+error.localizedDescription)}
    })
    private let settingsSnapshotDebouncer=PreviewDebouncer()
    private var settingsSnapshotDeferredForMotion=false
    private func scheduleDeferredSettingsSnapshot() {
        settingsSnapshotDebouncer.schedule(delay:0.2){[weak self] in
            guard let self=self else{return}
            if self.thumbnailMotion {self.settingsSnapshotDeferredForMotion=true}
            else {self.settingsSnapshotDeferredForMotion=false;self.submitSettingsSnapshot()}
        }
    }
    func restartApplication() {
        guard !exporting,!cropEditing else{return}
        flushSettings()
        let helper=Process()
        helper.executableURL=URL(fileURLWithPath:"/bin/sh")
        // Wait for this instance to exit before reopening, so the new model
        // cannot read the manifest while the old instance is still flushing.
        helper.arguments=["-c","while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open -n \"$2\"","restart",String(ProcessInfo.processInfo.processIdentifier),Bundle.main.bundlePath]
        do {try helper.run();NSApp.terminate(nil)}
        catch {
            showError("Unable to restart Storage Saver Studio: "+error.localizedDescription)
        }
    }
    func flushSettings(){flushScrollAdjustment?();finishSliderDraft();persistSettings();settingsWriter.flush();folderWriter.sync {};cameraSync.flush()}
    private func filmstripSnapshot()->PersistedFilmstrip {
        let records=filmstrip.entries.map {entry in
            let thumbnail=filmstripThumbnails[entry.id]
            return PersistedFilmstrip.Record(id:entry.id,source:entry.source,
                state:entry.id==filmstrip.selectedID ? editState:entry.state,
                opened:entry.opened,exportedURL:thumbnail?.exportedURL,rendered:thumbnail?.rendered ?? false,
                disposition:entry.disposition == .unmarked ? nil:entry.disposition,virtualCopy:entry.virtualCopy,reference:entry.reference,referencePaneEnabled:entry.referencePaneEnabled,captureDate:entry.captureDate)
        }
        return PersistedFilmstrip(entries:records,selectedID:filmstrip.selectedID)
    }
    private func persistSettings(deferred:Bool=false) {
        guard historyEnabled else{return}
        // Keep the latest unsaved edit available immediately, but avoid
        // recreating every carousel record for every pointer event.
        rememberUnsaved()
        if deferred {
            if thumbnailMotion {settingsSnapshotDeferredForMotion=true}
            else {scheduleDeferredSettingsSnapshot()}
        } else {
            settingsSnapshotDebouncer.cancel()
            settingsSnapshotDeferredForMotion=false
            submitSettingsSnapshot()
        }
    }
    private func submitSettingsSnapshot() {
        settingsWriter.submit(.init(controls:controls,advanced:advanced,editTouched:editTouched,curvesTouched:curvesTouched,
            lastUnsaved:lastUnsaved,filmstrip:filmstripPersistenceEnabled ? filmstripSnapshot():nil))
    }
    @Published var controls = Controls() {
        didSet {
            guard oldValue != controls else{return}
            let before=EditState(controls:oldValue,advanced:advanced,profile:activeSavedProfile,editTouched:editTouched,curvesTouched:curvesTouched)
            markTouched(before);recordEdit(before)
            if !applyingHistory {
                syncSelectedEdits(before:before,after:editState)
                persistSettings(deferred:true)
            }
            schedule()
        }
    }
    @Published var advanced = AdvancedSettings.defaults {
        didSet {
            guard oldValue != advanced else{return}
            let before=EditState(controls:controls,advanced:oldValue,profile:activeSavedProfile,editTouched:editTouched,curvesTouched:curvesTouched)
            markTouched(before);recordEdit(before)
            if !applyingHistory {
                syncSelectedEdits(before:before,after:editState)
                persistSettings(deferred:true)
            }
            schedule()
        }
    }
    @Published private(set) var imageFullscreen=false
    private weak var presentationWindow:NSWindow?
    private var presentationEnteredNativeFullscreen=false
    private var presentationTransitioning=false

    func toggleImageFullscreen() {
        if imageFullscreen {exitImageFullscreen();return}
        guard !cropEditing,photo != nil,let window=previewZoom.view?.window,
              window===NSApp.keyWindow,window.attachedSheet==nil else{return}
        presentationWindow=window
        presentationEnteredNativeFullscreen = !window.styleMask.contains(.fullScreen)
        presentationTransitioning=presentationEnteredNativeFullscreen
        previewZoom.select(.fit)
        imageFullscreen=true
        window.makeFirstResponder(nil)
        if presentationEnteredNativeFullscreen {window.toggleFullScreen(nil)}
    }

    func exitImageFullscreen() {
        guard imageFullscreen,!presentationTransitioning else{return}
        let window=presentationWindow
        let shouldExitNative=presentationEnteredNativeFullscreen && window?.styleMask.contains(.fullScreen)==true
        imageFullscreen=false
        presentationEnteredNativeFullscreen=false
        presentationWindow=nil
        if shouldExitNative {window?.toggleFullScreen(nil)}
    }

    func presentationDidEnterNative(_ notification:Notification) {
        if notification.object as? NSWindow === presentationWindow {presentationTransitioning=false}
    }

    func presentationDidExitNative(_ notification:Notification) {
        guard notification.object as? NSWindow === presentationWindow else{return}
        presentationTransitioning=false;presentationEnteredNativeFullscreen=false
        presentationWindow=nil;imageFullscreen=false
    }

    var cropApplyAction:(()->Void)?
    @Published private(set) var cropEditing=false
    @Published private(set) var cropEditorImage:NSImage?
    private var cropEditorToken=UUID()
    @discardableResult func beginCropEditor()->Bool {
        guard ready,!exporting,!imageFullscreen,let source=sourceURL,let original=originalPhoto else{return false}
        cropEditing=true;updateComparison()
        cropEditorImage=original
        let token=UUID(),settings=controls.dictionary,advancedSettings=advanced.dictionary
        cropEditorToken=token
        if advanced.cropSelection.isIdentity,let id=filmstrip.selectedID,
           previewCache.matching(id,key:timingKey) != nil,let photo=photo {
            cropEditorImage=photo
            // A current full-frame proxy is already the crop editor image.
            // Avoid immediately starting another RAW/GPU job as dragging begins.
            let available=photo.representations.map{max($0.pixelsWide,$0.pixelsHigh)}.max() ?? 0
            let desired=min(1440,max(rawWidth,rawHeight))
            if desired>0 && available>=desired-2 {return true}
        }
        previewQueue.async {
            do {
                if self.previewWorker==nil {self.previewWorker=try Worker()}
                let response=try self.previewWorker!.request(["op":"crop_preview","path":source.path,"settings":settings,"advanced":advancedSettings])
                let image=(response["image"] as? PreviewBitmap).map{bitmapImage($0.image)}
                DispatchQueue.main.async {
                    guard self.cropEditing,self.cropEditorToken==token,let image=image else{return}
                    self.cropEditorImage=image
                }
            } catch {
                // Keep the full original available if the edited proxy fails.
            }
        }
        return true
    }
    func cancelCropEditor() {
        guard cropEditing else{return}
        cropEditorToken=UUID();cropEditing=false;cropEditorImage=nil;updateComparison()
        DispatchQueue.main.asyncAfter(deadline:.now()+0.2){[weak self] in self?.scheduleViewport()}
    }
    func resetCrop() {
        cancelCropEditor()
        guard !advanced.cropSelection.isIdentity || filmstrip.selectedIDs.contains(where:{ id in
            id != filmstrip.selectedID && filmstrip.entry(id:id)?.state.advanced.cropSelection.isIdentity==false
        }) else{return}
        atomicEdit(replaceSelected:true,transformSelected:{$0.resettingCrop()}) {advanced.crop=nil}
    }
    func applyCrop(_ value:CropSettings) {
        guard cropEditing else{return}
        let normalized=value.sanitized
        cancelCropEditor()
        guard normalized != advanced.cropSelection else{return}
        atomicEdit {advanced.crop=normalized.isIdentity ? nil:normalized}
    }

    @Published var photo: NSImage?
    private var liveSDRPhoto:NSImage?
    private struct EncodedPresentation {
        let image:NSImage
        let sdr:NSImage
        let sdrBitmap:CGImage
        init(_ frame:LiveDisplayFrame) {
            image=NSImage(cgImage:frame.image,size:NSSize(width:frame.image.width,height:frame.image.height))
            sdr=NSImage(cgImage:frame.sdr,size:NSSize(width:frame.sdr.width,height:frame.sdr.height))
            sdrBitmap=frame.sdr
        }
    }
    private var encodedPresentation:EncodedPresentation?
    @Published private(set) var previewSelection=PhotoPreviewSelection(preferred:
        PhotoPreviewMode(rawValue:UserDefaults.standard.string(forKey:"preferredPhotoPreview") ?? "") ?? .encoded)
    var previewMode:PhotoPreviewMode {
        if switchPreview != nil {return .adjustments}
        if showsOriginal {return .original}
        if cropEditing || draftIndicator.active {return .adjustments}
        return previewSelection.visible == .encoded && encodedPresentation != nil ? .encoded:.adjustments
    }
    var displayedPhoto:NSImage? {
        if previewMode == .original {return uneditedPreview}
        if previewMode == .encoded,let encoded=encodedPresentation {
            return effectiveHDRDisplay ? encoded.image:encoded.sdr
        }
        return effectiveHDRDisplay ? (sliderDraftImage ?? photo):(sliderDraftSDR ?? liveSDRPhoto ?? photo)
    }
    var currentPreviewPresentation:PreviewPresentation? {
        guard !cropEditing else{return nil}
        if let provisional=switchPreview {
            return provisional.image.map{.init(image:$0,reference:$0,hdr:false,source:provisional.owner,mode:.adjustments,provisional:true)}
        }
        guard let image=displayedPhoto else{return nil}
        let reference=comparisonPhoto != nil || previewHasCrop ? (photo ?? image):(originalPhoto ?? image)
        return .init(image:image,reference:reference,hdr:effectiveHDRDisplay && previewMode != .original,
            source:filmstrip.selectedID,mode:previewMode)
    }
    private func alterPreviewSelection(_ change:(inout PhotoPreviewSelection)->Void) {
        var next=previewSelection;change(&next)
        if next != previewSelection {previewSelection=next}
        updateComparison()
    }
    private func beginAdjustmentPreview() {
        encodedPresentation=nil
        alterPreviewSelection{$0.beginAdjustment()}
    }
    func selectPreview(_ mode:PhotoPreviewMode) {
        guard !cropEditing,switchPreview==nil,filmstrip.selectedID != nil else{return}
        if mode == .original && originalPhoto==nil {return}
        alterPreviewSelection{$0.select(mode)}
        if mode != .original {UserDefaults.standard.set(mode.rawValue,forKey:"preferredPhotoPreview")}
    }
    private func installEncodedPresentation(_ next:EncodedPresentation?) {
        encodedPresentation=next
        alterPreviewSelection{$0.acceptEncoded(next != nil)}
    }
    @Published private(set) var originalPhoto:NSImage?
    @Published private(set) var comparisonPhoto:NSImage?
    var uneditedPreview:NSImage? {comparisonPhoto ?? originalPhoto}
    @Published private(set) var showsOriginal = false
    @Published private(set) var showsReferenceComparison=false
    private var comparisonShortcut=ComparisonShortcut()
    @Published private(set) var hdrDisplayShortcut=HDRDisplayShortcut()
    var effectiveHDRDisplay:Bool {hdrDisplayShortcut.effectiveDisplay(preferred:hdrDisplay)}
    private var spaceMonitor: Any?
    private var focusObservers: [NSObjectProtocol] = []
    private func updateComparison(refresh:Bool=true) {
        let original=comparisonShortcut.showing ||
            (!cropEditing && !draftIndicator.active && !comparisonShortcut.showingReference && previewSelection.visible == .original)
        if showsOriginal != original {showsOriginal=original}
        if showsReferenceComparison != comparisonShortcut.showingReference {
            showsReferenceComparison=comparisonShortcut.showingReference
        }
        if refresh && !cropEditing && !showsReferenceComparison {refreshMountedPreview()}
    }
    func setEyeHeld(_ held:Bool) {
        comparisonShortcut.pointerChanged(held && originalPhoto != nil)
        updateComparison()
    }
    private func cancelComparison() {
        comparisonShortcut.cancel()
        if hdrDisplayShortcut.isPressed {hdrDisplayShortcut.cancel()}
        updateComparison()
    }
    func installSpaceMonitor(referenceAvailable:@escaping ()->Bool={false}) {
        guard spaceMonitor == nil else { return }
        spaceMonitor = NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.keyUp]) { [weak self] event in
            guard !StaticCarouselWindow.owns(event),let self=self else{return event}
            let space=event.keyCode == 49 || event.charactersIgnoringModifiers == " "
            let hdr=event.charactersIgnoringModifiers?.lowercased() == "h"
            guard space || hdr else{return event}
            if event.type == .keyUp {
                if space && self.comparisonShortcut.isPressed {
                    self.comparisonShortcut.keyUp()
                    self.updateComparison()
                } else if hdr && self.hdrDisplayShortcut.isPressed {
                    self.hdrDisplayShortcut.keyUp()
                    self.refreshMountedPreview()
                } else {return event}
                return nil
            }
            let modifiers=event.modifierFlags.intersection([.command,.control,.option,.shift])
            let reference=space && modifiers == .control && referenceAvailable()
            guard (reference ? self.photo != nil : (space ? self.originalPhoto != nil : self.photo != nil)),
                  reference || modifiers.isEmpty,NSApp.modalWindow == nil,
                  NSApp.keyWindow?.attachedSheet==nil,NSApp.keyWindow?.sheetParent==nil else {return event}
            if let responder=NSApp.keyWindow?.firstResponder as? NSTextView,responder.isEditable {return event}
            if !event.isARepeat {
                if space {
                    self.comparisonShortcut.keyDown(target:reference ? .reference:.original)
                    self.updateComparison()
                } else {
                    self.hdrDisplayShortcut.keyDown()
                    self.refreshMountedPreview()
                }
            }
            return nil
        }
        for name in [NSApplication.didResignActiveNotification, NSWindow.didResignKeyNotification] {
            focusObservers.append(NotificationCenter.default.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in
                self?.cancelComparison()
            })
        }
    }
    func removeSpaceMonitor() {
        if let monitor=spaceMonitor { NSEvent.removeMonitor(monitor);spaceMonitor=nil }
        for observer in focusObservers { NotificationCenter.default.removeObserver(observer) }
        focusObservers.removeAll()
        cancelComparison()
    }
    var sourceIsRendered:Bool {filmstrip.selectedID.flatMap{id in filmstrip.entry(id:id)}.map{PhotoSource.isRendered($0.source)} ?? false}
    @Published var name = "No photo selected"
    private var previewWarning:(owner:UUID?,message:String)?
    private var status = "Drop a photo to start" {
        didSet {
            if status=="Encoded preview" {previewWarning=nil}
            else if status=="HDR unavailable · SDR fallback" || status=="Encoded preview unavailable" {
                let owner=filmstrip.selectedID
                if previewWarning?.owner != owner || previewWarning?.message != status {
                    previewWarning=(owner,status)
                    if notices.notice?.isError != true {notices.show(status,duration:5)}
                }
            }
        }
    }
    @Published var busy = false
    @Published var ready = false
    @Published var exportCompleted=0
    @Published var exportTotal=0
    @Published var exporting = false
    @Published var lastOutput: URL?
    @Published var lastJPEG: URL?
    @Published var hdrDisplay = true
    @Published var rawWidth=0
    @Published var rawHeight=0
    var resolutionChoice:Int {advanced.customWidth != nil && advanced.customHeight != nil ? -1:advanced.longEdge}
    var requestedDimensions:(Int,Int) {
        if let w=advanced.customWidth,let h=advanced.customHeight {return (w,h)}
        return outputDimensions(for:advanced.cropSelection)
    }
    func outputDimensions(for crop:CropSettings)->(Int,Int) {
        let rawW=rawWidth>0 ? rawWidth:5760,rawH=rawHeight>0 ? rawHeight:3840
        let (w,h)=crop.nativeDimensions(width:rawW,height:rawH)
        let box=requestedFitBox
        return NativePipeline.fit(w,h,boxWidth:box.0,boxHeight:box.1)
    }
    private var requestedFitBox:(Int,Int) {
        if let w=advanced.customWidth,let h=advanced.customHeight {return(w,h)}
        return(advanced.longEdge,advanced.longEdge)
    }
    func setResolution(_ choice:Int) {
        var next=advanced
        if choice == -1 {let (w,h)=requestedDimensions;next.customWidth=w;next.customHeight=h}
        else {next.longEdge=choice;next.customWidth=nil;next.customHeight=nil}
        advanced=next
    }
    func changeDimension(_ value:Int,width:Bool) {
        let (w,h)=requestedDimensions
        var next=advanced
        if width {next.customWidth=max(2,min(20000,value));next.customHeight=h}
        else {next.customWidth=w;next.customHeight=max(2,min(20000,value))}
        advanced=next
    }
    @Published var originalBytes:Int64=0
    @Published var outputSizes:[String:Int64]=[:]
    var sizeFormat:String {advanced.outputSelection}
    @Published var previewFormat=""
    func setOutputFamily(_ family:String) {
        guard family != advanced.outputFamily else{return}
        atomicEdit {
            var next=advanced
            let strength=next.switchFamily(family,hdrStrength:controls.hdr)
            advanced=next;controls.hdr=strength
        }
    }
    func setOutputVariant(_ selected:String) {
        if selected != advanced.outputSelection {advanced.outputFormat=selected}
    }
    @Published var sizesExact=false
    // True while a live preview is being generated or its latest successor is pending.
    @Published var sizesPending=false
    @Published var rawDevelopmentMS:Int?=nil
    @Published var rawDevelopmentCached=false
    @Published var previewMS:Int?=nil
    @Published var previewEncodeMS:Int?=nil
    private struct RenderKey:Equatable {
        let source:URL?
        let controls:Controls
        let advanced:AdvancedSettings
    }
    private func renderKey(source:URL,state:EditState)->RenderKey {
        RenderKey(source:source,controls:state.controls,advanced:state.advanced.renderIdentity)
    }
    private static func previewImage(_ render:PreviewCache<RenderKey>.Render)->NSImage? {
        if let image=render.display {return NSImage(cgImage:image,size:NSSize(width:image.width,height:image.height))}
        return NSImage(data:render.data)
    }
    private func queueCachedThumbnail(_ render:PreviewCache<RenderKey>.Render,for id:UUID) {
        guard wantedThumbnail(id),filmstripThumbnails[id]?.preview==nil,!cacheThumbnailRequests.contains(id) else{return}
        cacheThumbnailRequests.insert(id)
        thumbnailQueue.async {
            let thumb=render.sdrDisplay.flatMap{FilmstripThumbnailImage.make($0)} ?? thumbnailImage(data:render.data)
            DispatchQueue.main.async {
                self.backgroundThumbnailResult {
                    self.cacheThumbnailRequests.remove(id)
                    guard let thumb=thumb,self.wantedThumbnail(id),self.filmstrip.entry(id:id) != nil,
                          self.previewCache.latest(id)?.key==render.key,self.filmstripThumbnails[id]?.preview==nil else{return}
                    var value=self.filmstripThumbnails[id] ?? FilmstripThumbnail()
                    value.preview=thumb;value.rememberAspect();self.filmstripThumbnails[id]=value
                    self.noteThumbnail(id)
                }
            }
        }
    }
    private static func cachedRender(key:RenderKey,data:Data,response:[String:Any])->PreviewCache<RenderKey>.Render {
        .init(key:key,data:data,sizes:(response["sizes"] as? [String:NSNumber] ?? [:]).mapValues{$0.int64Value},
            format:response["preview_format"] as? String ?? "",
            originalBytes:(response["original_bytes"] as? NSNumber)?.int64Value ?? 0,
            developmentMS:(response["development_ms"] as? NSNumber)?.intValue,
            developmentCached:response["development_cached"] as? Bool ?? false,
            previewMS:(response["ms"] as? NSNumber)?.intValue,
            encodeMS:(response["encode_ms"] as? NSNumber)?.intValue,
            comparison:(response["comparison_image"] as? PreviewBitmap).map{.init(image:$0.image)})
    }
    /// Push completed frames directly into the mounted AppKit viewer so
    /// native slider tracking cannot postpone display until mouse-up.
    private func refreshMountedPreview() {
        guard !cropEditing else{return}
        previewZoom.refresh()
    }
    private func showCachedRender(_ render:PreviewCache<RenderKey>.Render,image:NSImage) {
        if let id=filmstrip.selectedID {queueCachedThumbnail(render,for:id)}
        sliderDraftImage=nil;sliderDraftSDR=nil;onDragScope?(nil)
        comparisonPhoto=render.comparison.map{bitmapImage($0.image)}
        liveSDRPhoto=render.sdrDisplay.map{NSImage(cgImage:$0,size:NSSize(width:$0.width,height:$0.height))}
        photo=image
        finishSwitchPreview(for:filmstrip.selectedID)
        refreshMountedPreview()
        originalBytes=render.originalBytes
        if let exported=measuredExport(render.key) {
            outputSizes=exported.sizes;sizesExact=true
        } else {outputSizes=render.sizes;sizesExact=false}
        previewFormat=render.format
        rawDevelopmentMS=render.developmentMS;rawDevelopmentCached=render.developmentCached
        previewMS=render.previewMS;previewEncodeMS=render.encodeMS
        sizesPending=false
        status="Encoded preview"
        if let id=filmstrip.selectedID {decodeCachedFile(render,for:id)}
    }
    private struct ExportTiming {
        let key:RenderKey
        let id:UUID
        let settings:UnsavedSettings
        let ms:Int
        let sizes:[String:Int64]
    }
    @Published private var exportTimings:[ExportTiming]=[]
    private var currentSnapshot:UnsavedSettings {
        UnsavedSettings(controls:controls,advanced:advanced,editTouched:editTouched,curvesTouched:curvesTouched)
    }
    private func measuredExport(_ key:RenderKey)->ExportTiming? {
        let snapshot=currentSnapshot
        return exportTimings.last{$0.id==filmstrip.selectedID && $0.key==key && $0.settings==snapshot}
    }
    private var timingKey:RenderKey {RenderKey(source:sourceURL,controls:controls,advanced:advanced.renderIdentity)}
    var exportMS:Int? {
        guard !exportTimings.isEmpty else{return nil}
        let key=timingKey
        return measuredExport(key)?.ms
    }
    func acceptSizes(_ response:[String:Any],exact:Bool) {
        if let n=response["original_bytes"] as? NSNumber {originalBytes=n.int64Value}
        if exact {
            if let d=response["sizes"] as? [String:NSNumber] {outputSizes=d.mapValues{$0.int64Value}}
            sizesExact=true
        } else {
            if let exported=measuredExport(timingKey) {
                outputSizes=exported.sizes;sizesExact=true
            } else if !sizesExact,let d=response["sizes"] as? [String:NSNumber] {outputSizes=d.mapValues{$0.int64Value}}
            sizesPending=false
        }
        if let s=response["preview_format"] as? String {previewFormat=s}
        if !exact {
            previewMS=(response["ms"] as? NSNumber)?.intValue
            previewEncodeMS=(response["encode_ms"] as? NSNumber)?.intValue
            if let n=response["development_ms"] as? NSNumber {rawDevelopmentMS=n.intValue}
            rawDevelopmentCached=response["development_cached"] as? Bool ?? false
        }
    }
    private let previewQueue=DispatchQueue(label:"PhotoLab.preview",qos:.userInitiated)
    private let measurementQueue=DispatchQueue(label:"PhotoLab.export-measurement",qos:.utility)
    private var measurementWork:DispatchWorkItem?
    private func measureExportSize(key:RenderKey,itemID:UUID?) {
        measurementWork?.cancel()
        guard let source=key.source,let itemID,!exporting,sliderDraft==nil,
              measuredExport(key)==nil else{return}
        let snapshot=currentSnapshot,copy=filmstrip.entry(id:itemID)?.virtualCopy
        let token=estimateToken
        let cancellation=DispatchWorkItem {}
        measurementWork=cancellation
        measurementQueue.asyncAfter(deadline:.now()+1) { [weak self] in
            guard let self,!cancellation.isCancelled else{return}
            do {
                let worker=try Worker(quality:.utility,cpuBudget:1)
                let editor=try JSONSerialization.jsonObject(with:JSONEncoder().encode(snapshot))
                var request:[String:Any]=["op":"measure_export","path":source.path,"editor_settings":editor,
                    "settings":snapshot.controls.dictionary,"advanced":snapshot.advanced.dictionary]
                if let copy {request["virtual_copy"]=copy}
                let result=try worker.request(request)
                DispatchQueue.main.async {
                    guard self.estimateToken==token,self.timingKey==key,self.filmstrip.selectedID==itemID,self.currentSnapshot==snapshot,
                          self.sliderDraft==nil,!self.exporting,
                          let sizes=result["sizes"] as? [String:NSNumber] else{return}
                    self.exportTimings.removeAll{$0.id==itemID && $0.key==key}
                    self.exportTimings.append(.init(key:key,id:itemID,settings:snapshot,ms:0,sizes:sizes.mapValues{$0.int64Value}))
                    if self.exportTimings.count>50 {self.exportTimings.removeFirst()}
                    self.acceptSizes(result,exact:true)
                }
            } catch {
                // Keep the provisional estimate if full encoding is unavailable.
            }
        }
    }
    private let estimateQueue=DispatchQueue(label:"PhotoLab.preview-encoding",qos:.utility)
    private let encodedDecodeQueue=DispatchQueue(label:"PhotoLab.preview-readback",qos:.utility)
    private var cachedDecodeWork:DispatchWorkItem?
    private func decodeCachedFile(_ render:PreviewCache<RenderKey>.Render,for id:UUID) {
        guard render.format==render.key.advanced.outputSelection,!render.data.isEmpty else{return}
        measureExportSize(key:render.key,itemID:id)
        let token=estimateToken,key=render.key
        cachedDecodeWork?.cancel()
        let work=DispatchWorkItem {
            let result=(try? NativePipeline.decodeEncodedPreview(render.data,format:render.format)).map{EncodedPresentation($0)}
            RunLoop.main.perform(inModes:[.common,.eventTracking]) {
                guard self.estimateToken==token,self.loaded,self.timingKey==key,self.filmstrip.selectedID==id,self.sliderDraft==nil else{return}
                if result==nil {self.status="Encoded preview unavailable"}
                self.installEncodedPresentation(result)
            }
        }
        cachedDecodeWork=work
        encodedDecodeQueue.async(execute:work)
    }
    private var estimateRunning=false
    private var pendingEstimate:(()->Void)?
    private var estimateToken=UUID()
    private func invalidateEstimate() {
        measurementWork?.cancel();measurementWork=nil
        estimateToken=UUID();pendingEstimate=nil
        cachedDecodeWork?.cancel();cachedDecodeWork=nil
    }
    private func startEstimate() {
        guard !estimateRunning,let job=pendingEstimate else{return}
        pendingEstimate=nil;estimateRunning=true
        job()
    }
    private func queueEstimate(_ encode:@escaping ()->[String:Any],key:RenderKey,itemID:UUID?) {
        let token=UUID();estimateToken=token
        // Only compression waits briefly for idle; display pixels never wait.
        DispatchQueue.main.asyncAfter(deadline:.now()+0.18) {
            guard self.estimateToken==token,self.loaded,self.timingKey==key,self.filmstrip.selectedID==itemID else{return}
            self.pendingEstimate={
                self.estimateQueue.async {
                    let output=encode()
                    let decoded:EncodedPresentation?
                    if let data=output["image"] as? Data,
                       let format=output["preview_format"] as? String,format==key.advanced.outputSelection {
                        decoded=(try? NativePipeline.decodeEncodedPreview(data,format:format)).map{EncodedPresentation($0)}
                    } else {decoded=nil}
                    RunLoop.main.perform(inModes:[.common,.eventTracking]) {
                        self.estimateRunning=false
                        if self.estimateToken==token,self.loaded,self.timingKey==key,self.filmstrip.selectedID==itemID {
                            if let error=output["encoding_error"] as? String {
                                self.sizesPending=false;self.outputSizes=[:];self.status="Encoding estimate unavailable"
                                NSLog("Photo Lab preview encoding unavailable: %@",error)
                            } else {
                                if let itemID=itemID,var cached=self.previewCache.latest(itemID),cached.key==key {
                                    cached.data=output["image"] as? Data ?? Data()
                                    cached.sizes=(output["sizes"] as? [String:NSNumber] ?? [:]).mapValues{$0.int64Value}
                                    cached.format=output["preview_format"] as? String ?? cached.format
                                    cached.encodeMS=output["encode_ms"] as? Int
                                    self.previewCache.store(cached,for:itemID)
                                }
                                self.status=decoded==nil ? "Encoded preview unavailable":"Encoded preview"
                                self.acceptSizes(output,exact:false)
                                self.installEncodedPresentation(decoded)
                                self.measureExportSize(key:key,itemID:itemID)
                            }
                        }
                        self.startEstimate()
                    }
                }
            }
            self.startEstimate()
        }
    }
    private let exportQueue=DispatchQueue(label:"PhotoLab.export",qos:.utility)
    private var exportSession=ExportSession()
    private let profileQueue=DispatchQueue(label:"PhotoLab.profiles",qos:.utility)
    private var previewWorker:Worker?
    var auxiliarySourceURL:URL? {sourceIsRendered ? sourceURL:nil}
    private var sourceURL:URL?
    private var previewGate=LatestPreviewGate()
    private var loaded = false
    private var first = true
    func start() {
        guard first else { return }; first = false
        configureSources()
        let args = ProcessInfo.processInfo.arguments
        let defaults = UserDefaults.standard
        if let data=defaults.data(forKey:"lastUnsavedSettings"),var snapshot=try? JSONDecoder().decode(UnsavedSettings.self,from:data) {
            snapshot.advanced.migrateCurves()
            snapshot.advanced.syncFavorites(hdrStrength:snapshot.controls.hdr)
            lastUnsaved=snapshot
        }
        if let encoded=defaults.data(forKey:"controls"),let saved=try? JSONDecoder().decode(Controls.self,from:encoded) { controls=saved }
        if args.count > 4, let data=args[4].data(using:.utf8),let saved=try? JSONDecoder().decode(Controls.self,from:data) { controls=saved }
        if let data=defaults.data(forKey:"advanced"),var saved=try? JSONDecoder().decode(AdvancedSettings.self,from:data) { saved.migrateCurves();saved.syncFavorites(hdrStrength:controls.hdr);advanced=saved }
        loadLibrary()
        let current=savedProfiles.first(where:{$0.id==activeSavedProfile}) ?? (activeSavedProfile==SavedSettings.learnedID ? .learned:.neutral)
        editTouched=defaults.object(forKey:"editTouched") as? Bool ?? (!controls.editMatches(current.controls) || !advanced.editMatches(current.advanced))
        curvesTouched=defaults.object(forKey:"curvesTouched") as? Bool ?? !advanced.curvesMatch(current.advanced)
        let requestedURL:URL? = args.count>1 && FileManager.default.fileExists(atPath:args[1]) ? URL(fileURLWithPath:args[1]):nil
        var restored=false
        do {
            if let saved=try settingsWriter.loadFilmstrip(),!saved.entries.isEmpty {
                restoreFilmstrip(saved,requestedURL:requestedURL)
                restored=true
            }
        } catch {
            filmstripPersistenceEnabled=false
            self.showError("Cannot restore carousel; the original manifest was preserved. "+error.localizedDescription)
        }
        if !restored {
            if let requestedURL=requestedURL {_=queueRawFiles([requestedURL])}
            else if let path=defaults.string(forKey:"lastRaw"),FileManager.default.fileExists(atPath:path) {
                _=queueRawFiles([URL(fileURLWithPath:path)])
            }
        }
        historyEnabled=true
        persistSettings()
    }
    private func load(_ url: URL) {
        guard !busy else {return}
        if let entry=filmstrip.entry(id:filmstrip.selectedID) {prepareSwitchPreview(entry)}
        previewCache.pin(filmstrip.selectedID)
        cancelCropEditor()
        clearSliderDraft();invalidateEstimate();previewGate.invalidateSource(); loaded = false; ready = false
        busy = true; status = PhotoSource.isRendered(url) ? "Decoding image…":"Developing RAW…"; name = filmstrip.entry(id:filmstrip.selectedID)?.displayName ?? url.lastPathComponent
        let cachedThumbnail=filmstrip.selectedID.flatMap{filmstripThumbnails[$0]}
        liveSDRPhoto=nil
        encodedPresentation=nil
        photo=cachedThumbnail?.preview ?? cachedThumbnail?.exported ?? cachedThumbnail?.original
        originalPhoto=nil;comparisonPhoto=nil;sourceURL=nil
        alterPreviewSelection{$0.beginAdjustment()};cancelComparison()
        rawWidth=0;rawHeight=0
        outputSizes=[:];originalBytes=0;sizesPending=true;sizesExact=false
        rawDevelopmentMS=nil;rawDevelopmentCached=false;previewMS=nil;previewEncodeMS=nil;previewFormat=""
        if let itemID=filmstrip.selectedID,let original=previewCache.original(itemID) {
            let neutral=bitmapImage(original.image)
            originalPhoto=neutral;sourceURL=url
            if let id=filmstrip.selectedID {offerSwitchPreview(neutral,quality:.developedOriginal,for:id)}
            rawWidth=original.width;rawHeight=original.height
            ready=true;loaded=true;busy=false
            UserDefaults.standard.set(url.path,forKey:"lastRaw")
            if let cached=previewCache.matching(itemID,key:timingKey),cached.display != nil,let image=Self.previewImage(cached) {
                showCachedRender(cached,image:image)
                let revision=filmstripThumbnails[itemID,default:FilmstripThumbnail()].renderState.queue()
                _=filmstripThumbnails[itemID,default:FilmstripThumbnail()].renderState.complete(revision)
                return
            }
            if let latest=previewCache.latest(itemID) {
                comparisonPhoto=latest.comparison.map{bitmapImage($0.image)}
                if latest.display != nil {
                    liveSDRPhoto=latest.sdrDisplay.map{NSImage(cgImage:$0,size:NSSize(width:$0.width,height:$0.height))}
                    photo=Self.previewImage(latest)
                }
                originalBytes=latest.originalBytes
            }
            schedule()
            return
        }
        loadGeneration=UUID()
        let token=loadGeneration
        let snapshot=advanced,itemID=filmstrip.selectedID
        let loadRevision=itemID.map{id in
            let revision=filmstripThumbnails[id,default:FilmstripThumbnail()].renderState.queue()
            filmstripThumbnails[id,default:FilmstripThumbnail()].renderState.begin(revision)
            return revision
        }
        previewQueue.async {
            do {
                if self.previewWorker == nil {self.previewWorker=try Worker()}
                let response=try self.previewWorker!.request(["op":"load","path":url.path,"advanced":snapshot.dictionary,
                    "original_options":AdvancedSettings.defaults.dictionary["raw_options"] as! [String:Any]])
                let bitmap=(response["original_image"] as? PreviewBitmap)?.image
                let original=bitmap.map(bitmapImage)
                let thumb=bitmap.flatMap{FilmstripThumbnailImage.make($0)}
                DispatchQueue.main.async {
                    guard self.loadGeneration==token else{return}
                    self.loaded = true; self.ready = true; self.busy = false
                    self.originalPhoto=original
                    if let itemID,let original {self.offerSwitchPreview(original,quality:.developedOriginal,for:itemID)}
                    if let itemID,let bitmap {
                        self.previewCache.storeOriginal(.init(image:bitmap,width:response["width"] as? Int ?? 0,height:response["height"] as? Int ?? 0),for:itemID)
                        if let thumb=thumb {self.filmstripThumbnails[itemID,default:FilmstripThumbnail()].original=thumb;self.noteThumbnail(itemID)}
                    }
                    self.sourceURL=url
                    UserDefaults.standard.set(url.path,forKey:"lastRaw")
                    if let n=response["original_bytes"] as? NSNumber {self.originalBytes=n.int64Value}
                    self.rawDevelopmentMS=(response["development_ms"] as? NSNumber)?.intValue
                    self.rawWidth=(response["width"] as? NSNumber)?.intValue ?? 0
                    self.rawHeight=(response["height"] as? NSNumber)?.intValue ?? 0
                    self.status = "\(PhotoSource.isRendered(url) ? url.pathExtension.uppercased():"RAW") \(response["width"] ?? "?") × \(response["height"] ?? "?")"
                    if !self.selectPendingFilmstrip() {self.schedule()}
                }
            } catch {DispatchQueue.main.async {
                guard self.loadGeneration==token else{return}
                self.busy=false
                if let id=itemID,!FileManager.default.fileExists(atPath:url.path),!self.exporting {self.removeCarouselPhotos([id]);return}
                self.showError(error.localizedDescription);self.status="Photo load failed";self.sizesPending=false
                if let id=itemID,let revision=loadRevision {self.filmstripThumbnails[id,default:FilmstripThumbnail()].renderState.failed(revision)}
                _=self.selectPendingFilmstrip()
            }}
        }
    }
    // Retain legacy clipboard calibration without exposing a GUI control.
    private var autoExposureTarget:Double = {
        let stored=UserDefaults.standard.double(forKey:"autoExposureTarget")
        return stored.isFinite && stored >= 0.005 && stored <= 0.25 ? stored : 0.0325
    }() {didSet {UserDefaults.standard.set(autoExposureTarget,forKey:"autoExposureTarget")}}
    private var autoExposureHighlightCeiling:Double = {
        let stored=UserDefaults.standard.double(forKey:"autoExposureHighlightCeiling")
        return stored.isFinite && stored >= 0.8 && stored <= 1.5 ? stored : 1.2
    }() {didSet {UserDefaults.standard.set(autoExposureHighlightCeiling,forKey:"autoExposureHighlightCeiling")}}
    func resetAll() {
        let transform:(EditState)->EditState={$0.resettingAdjustments(profile:SavedSettings.defaultID)}
        let next=transform(editState)
        atomicEdit(replaceSelected:true,transformSelected:transform) {
            controls=next.controls;advanced=next.advanced
            activeSavedProfile=next.profile
            editTouched=false;curvesTouched=false
            UserDefaults.standard.set(SavedSettings.defaultID.uuidString,forKey:"savedProfileID")
        }
        showMessage("Adjustments reset; output and HDR retained")
    }
    func resetHDR() {
        let transform:(EditState)->EditState={$0.resettingHDR()}
        atomicEdit(replaceSelected:true,transformSelected:transform) {
            let next=transform(editState)
            controls=next.controls;advanced=next.advanced
        }
        showMessage("HDR adjustments reset")
    }
    private var sliderDraft:SliderDraft?
    private var sliderDraftOwner:UUID?
    private var sliderDraftImage:NSImage?
    private var sliderDraftSDR:NSImage?
    private struct DraftFrame {
        let key:RenderKey
        let itemID:UUID?
        let frame:LiveDisplayFrame
        let image:NSImage
        let thumbnail:NSImage?
        let comparison:NSImage?
        let response:[String:Any]
        let encode:()->[String:Any]
    }
    private var latestDraftFrame:DraftFrame?
    private var committingSliderDraft=false
    private var lastDraftScopeTime:TimeInterval=0
    var onDragScope:((ScopeInput?)->Void)?
    private var liveRenderKey:RenderKey {
        guard let draft=sliderDraft else{return timingKey}
        return RenderKey(source:sourceURL,controls:draft.controls,advanced:draft.advanced.renderIdentity)
    }
    func updateSliderDraft(_ field:SliderDraftField,value:Double) {
        let owner=filmstrip.selectedID
        if sliderDraft?.field != field || sliderDraftOwner != owner {
            finishSliderDraft()
            sliderDraft=SliderDraft(controls:controls,advanced:advanced,field:field,value:value)
            sliderDraftOwner=owner
            lastDraftScopeTime=0
            if loaded {
                invalidateEstimate();draftIndicator.set(true)
                updateComparison(refresh:false)
            }
        } else {
            sliderDraft?.update(value)
        }
        guard loaded else{return}
        // No @Published edit, history, carousel or persistence changes here.
        // The preview gate keeps only the newest private snapshot.
        previewGate.request()
        render()
    }
    func finishSliderDraft() {
        guard let draft=sliderDraft else{return}
        let owner=sliderDraftOwner
        sliderDraft=nil;sliderDraftOwner=nil
        guard owner==filmstrip.selectedID else {
            sliderDraftImage=nil;sliderDraftSDR=nil;latestDraftFrame=nil;draftIndicator.set(false);onDragScope?(nil);return
        }
        if draftIndicator.active {
            beginAdjustmentPreview()
            if sizesExact {sizesExact=false}
            if !sizesPending {sizesPending=true}
            draftIndicator.set(false)
        }
        committingSliderDraft=true
        // Commit exactly one changed property to the actual model, preserving
        // unrelated settings and normal per-photo undo/synchronization.
        history.boundary()
        switch draft.field {
        case .controls(let key):controls[keyPath:key]=draft.value
        case .advanced(let key):advanced[keyPath:key]=draft.value
        }
        history.boundary()
        committingSliderDraft=false
        if loaded,let final=latestDraftFrame,final.key==timingKey,final.itemID==owner {
            // The last drag frame already represents the exact committed
            // value. Reuse it and invalidate any older in-flight preview.
            previewGate.request()
            previewGate.useCachedFrame()
            publishPreviewFrame(final,final:true)
        } else {schedule()}
        latestDraftFrame=nil
        scheduleViewport()
    }
    private func clearSliderDraft() {
        sliderDraft=nil;sliderDraftOwner=nil;sliderDraftImage=nil;sliderDraftSDR=nil;latestDraftFrame=nil
        draftIndicator.set(false);onDragScope?(nil)
    }
    func schedule() {
        guard loaded,!committingSliderDraft else{return}
        invalidateEstimate();beginAdjustmentPreview()
        previewGate.request()
        if let id=filmstrip.selectedID,let cached=previewCache.matching(id,key:timingKey),cached.display != nil,let image=Self.previewImage(cached) {
            previewGate.useCachedFrame()
            showCachedRender(cached,image:image)
            let revision=filmstripThumbnails[id,default:FilmstripThumbnail()].renderState.queue()
            _=filmstripThumbnails[id,default:FilmstripThumbnail()].renderState.complete(revision)
            return
        }
        if sizesExact {sizesExact=false}
        if let id=filmstrip.selectedID,filmstripThumbnails[id]?.renderState.phase != .pending {
            filmstripThumbnails[id,default:FilmstripThumbnail()].renderState.queue()
        }
        if !sizesPending {sizesPending=true}
        if status != "Rendering preview…" {status="Rendering preview…"}
        render()
    }
    func render() {
        guard loaded,let source=sourceURL,let ticket=previewGate.begin() else{return}
        if sliderDraft==nil {
            if !sizesPending {sizesPending=true}
            if status != "Rendering preview…" {status="Rendering preview…"}
        }
        let settings=sliderDraft?.controls ?? controls,advancedSettings=sliderDraft?.advanced ?? advanced,itemID=filmstrip.selectedID,key=liveRenderKey
        let thumbnailRevision=itemID.flatMap{filmstripThumbnails[$0]?.renderState.revision}
        if sliderDraft==nil,let itemID=itemID,let revision=thumbnailRevision {filmstripThumbnails[itemID,default:FilmstripThumbnail()].renderState.begin(revision)}
        previewQueue.async {
            do {
                if self.previewWorker==nil {self.previewWorker=try Worker()}
                let r=try self.previewWorker!.request(["op":"live_preview","path":source.path,"settings":settings.dictionary,"advanced":advancedSettings.dictionary,
                    "comparison_options":AdvancedSettings.defaults.dictionary["raw_options"]!])
                guard let frame=r["display"] as? LiveDisplayFrame,let encode=r["encode_preview"] as? ()->[String:Any] else {
                    throw NSError(domain:"PhotoLab",code:5,userInfo:[NSLocalizedDescriptionKey:"Unreadable preview"])
                }
                let display=frame.image,sdr=frame.sdr
                let image=NSImage(cgImage:display,size:NSSize(width:display.width,height:display.height))
                let thumb=FilmstripThumbnailImage.make(sdr)
                let comparison=(r["comparison_image"] as? PreviewBitmap).map{bitmapImage($0.image)}
                RunLoop.main.perform(inModes:[.common,.eventTracking]) {
                    let completion=self.previewGate.finish(ticket)
                    // Show intermediate frames from this photo, even during a
                    // continuous drag. Cache the actual rendered settings so
                    // comparison/crop geometry and scopes follow the pixels.
                    if completion != .discard,self.loaded,self.filmstrip.selectedID==itemID,self.sourceURL==source {
                        let result=DraftFrame(key:key,itemID:itemID,frame:frame,image:image,thumbnail:thumb,comparison:comparison,response:r,encode:encode)
                        if self.sliderDraft != nil {
                            // Present directly in the mounted native viewer. No
                            // global ObservableObject notification per frame.
                            self.latestDraftFrame=result
                            self.sliderDraftImage=image
                            self.sliderDraftSDR=NSImage(cgImage:sdr,size:NSSize(width:sdr.width,height:sdr.height))
                            if !self.showsReferenceComparison {self.refreshMountedPreview()}
                            let now=ProcessInfo.processInfo.systemUptime
                            if now-self.lastDraftScopeTime>=0.15 {
                                self.lastDraftScopeTime=now
                                self.onDragScope?(.init(id:UUID(),data:Data(),image:sdr))
                            }
                            self.render()
                            return
                        }
                        if self.sliderDraftImage != nil && key != self.timingKey {
                            self.render()
                            return
                        }
                        let final=completion == .latest || self.timingKey==key
                        if final {self.previewGate.useCachedFrame()}
                        self.publishPreviewFrame(result,final:final)
                    }
                    // Start only the newest outstanding request, never enqueue
                    // every slider event or wait for the user to stop dragging.
                    self.render()
                }
            } catch {RunLoop.main.perform(inModes:[.common,.eventTracking]) {
                let completion=self.previewGate.finish(ticket)
                if completion == .latest,self.loaded,self.filmstrip.selectedID==itemID,self.sourceURL==source {
                    if let itemID=itemID,!FileManager.default.fileExists(atPath:source.path),!self.exporting {
                        self.removeCarouselPhotos([itemID]);return
                    }
                    if self.sliderDraft != nil {self.render();return}
                    self.sliderDraftImage=nil;self.sliderDraftSDR=nil;self.onDragScope?(nil)
                    self.showError(error.localizedDescription);self.status="Preview failed";self.sizesPending=false
                    if let itemID=itemID,let revision=thumbnailRevision {self.filmstripThumbnails[itemID,default:FilmstripThumbnail()].renderState.failed(revision)}
                }
                self.render()
            }}
        }
    }
    private func publishPreviewFrame(_ result:DraftFrame,final:Bool) {
        sliderDraftImage=nil;sliderDraftSDR=nil
        onDragScope?(nil)
        comparisonPhoto=result.comparison
        var reused:PreviewCache<RenderKey>.Render?
        if let id=result.itemID {
            var cached=Self.cachedRender(key:result.key,data:Data(),response:result.response)
            if final,let prior=previewCache.matching(id,key:result.key),prior.format==result.key.advanced.outputSelection {
                cached.data=prior.data;cached.sizes=prior.sizes;cached.format=prior.format;cached.encodeMS=prior.encodeMS
                reused=cached
            }
            cached.display=result.frame.image;cached.sdrDisplay=result.frame.sdr
            previewCache.store(cached,for:id)
        }
        let sdr=result.frame.sdr
        liveSDRPhoto=NSImage(cgImage:sdr,size:NSSize(width:sdr.width,height:sdr.height))
        photo=result.image
        finishSwitchPreview(for:result.itemID)
        if !showsReferenceComparison {refreshMountedPreview()}
        guard final else{return}
        if let id=result.itemID {
            // Reuse a completed draft even if no new thumbnail revision was
            // queued yet (all carousel work was deferred during dragging).
            if filmstripThumbnails[id]?.renderState.phase == .complete {
                _=filmstripThumbnails[id,default:FilmstripThumbnail()].renderState.queue()
            }
            if let revision=filmstripThumbnails[id]?.renderState.revision,
               filmstripThumbnails[id,default:FilmstripThumbnail()].renderState.complete(revision) {
                if let thumb=result.thumbnail {filmstripThumbnails[id,default:FilmstripThumbnail()].preview=thumb;filmstripThumbnails[id,default:FilmstripThumbnail()].rememberAspect();noteThumbnail(id)}
                persistSettings()
            }
        }
        originalBytes=(result.response["original_bytes"] as? NSNumber)?.int64Value ?? originalBytes
        previewFormat=result.response["preview_format"] as? String ?? previewFormat
        if let reused=reused,let id=result.itemID {
            status="Encoded preview"
            acceptSizes(["sizes":reused.sizes,"preview_format":reused.format],exact:false)
            decodeCachedFile(reused,for:id)
        } else {queueEstimate(result.encode,key:result.key,itemID:result.itemID)}
    }
    private struct ExportJob {
        let id:UUID
        let source:URL
        let snapshot:UnsavedSettings
        let key:RenderKey
        let family:String
        let virtualCopy:VirtualPhotoCopy?
        let overwrite:ExportSession.Target?
    }
    /// Choose a session save folder without writing any photo.
    @discardableResult func setSavePath()->Bool {
        guard !exporting else{return false}
        let panel=NSOpenPanel();panel.title="Set Save Path"
        panel.message="Choose the destination folder for photos. Settings are saved in its .sss subfolder."
        panel.prompt="Choose"
        panel.canChooseDirectories=true;panel.canChooseFiles=false;panel.canCreateDirectories=true
        panel.directoryURL=exportSession.destination
        guard panel.runModal() == .OK,let url=panel.url else{return false}
        exportSession.chooseDestination(url)
        return true
    }
    func gridDisposition(_ source:URL?)->PhotoDisposition {
        guard let source,let id=filmstrip.originalID(for:source) else{return .unmarked}
        return filmstrip.entry(id:id)?.disposition ?? .unmarked
    }
    var batchExportScopes:Set<FilmstripExportScope> {
        guard (ready || gridVisible) && !exporting && !cropEditing else{return []}
        return filmstrip.batchExportScopes(in:showingEntireLibrary ? nil:collectionIDs)
    }
    func export(chooseDestination:Bool=false,scope:FilmstripExportScope = .selection) {
        flushScrollAdjustment?();finishSliderDraft()
        guard (ready || (gridVisible && scope != .selection)) && !exporting && !cropEditing else{return}
        let visible=showingEntireLibrary ? nil:Set(collectionIDs)
        let items=filmstrip.exportItems(activeState:editState,scope:scope).filter{visible?.contains($0.entry.id) ?? true}
        guard !items.isEmpty else{return}
        let requestedPicker=chooseDestination || exportSession.destination==nil
        if requestedPicker {
            guard setSavePath() else{return}
        }
        guard let url=exportSession.destination else{return}
        let jobs=items.map {item in
            let state=item.state,source=item.entry.source
            let family=state.advanced.outputFamily
            let snapshot=UnsavedSettings(controls:state.controls,advanced:state.advanced,editTouched:state.editTouched,curvesTouched:state.curvesTouched)
            return ExportJob(id:item.entry.id,source:source,snapshot:snapshot,
                key:RenderKey(source:source,controls:state.controls,advanced:state.advanced.renderIdentity),
                family:family,virtualCopy:item.entry.virtualCopy,overwrite:exportSession.target(source:source,folder:url,family:family,copyID:item.entry.virtualCopy?.id))
        }
        exportCompleted=0;exportTotal=jobs.count
        exporting=true;status="Saving output…"
        for job in jobs {filmstripThumbnails[job.id,default:FilmstripThumbnail()].renderState.exportActivity = .pending}
        exportQueue.async {
            let workers=PerformanceBudget.exportWorkers(jobs:jobs.count)
            let threads=PerformanceBudget.exportCPUThreads(workers:workers)
            let results=BoundedBatch.run(jobs,workers:workers){job -> Result<URL,Error> in
                    DispatchQueue.main.async {self.filmstripThumbnails[job.id,default:FilmstripThumbnail()].renderState.exportActivity = .rendering}
                    defer {DispatchQueue.main.async {self.exportCompleted+=1}}
                    do {
                        let worker=try Worker(quality:.utility,cpuBudget:threads)
                        let editorSettings=try JSONSerialization.jsonObject(with:JSONEncoder().encode(job.snapshot))
                        var request:[String:Any]=["op":"export","path":job.source.path,"settings":job.snapshot.controls.dictionary,
                            "advanced":job.snapshot.advanced.dictionary,"destination":url.path,"editor_settings":editorSettings]
                        if let virtualCopy=job.virtualCopy {request["virtual_copy"]=virtualCopy}
                        if let overwrite=job.overwrite {request["overwrite"]=overwrite.dictionary}
                        let r=try worker.request(request)
                        guard let file=r["file"] as? String,let sidecar=r["sidecar"] as? String,!file.isEmpty,!sidecar.isEmpty else{throw CocoaError(.fileWriteUnknown)}
                        let exportedURL=URL(fileURLWithPath:file)
                        DispatchQueue.main.async {
                            self.exportSession.remember(source:job.source,folder:url,family:job.family,copyID:job.virtualCopy?.id,file:exportedURL,sidecar:URL(fileURLWithPath:sidecar))
                            self.filmstripThumbnails[job.id,default:FilmstripThumbnail()].exportedURL=exportedURL
                            self.filmstripThumbnails[job.id,default:FilmstripThumbnail()].exportRevision+=1
                            self.filmstripThumbnails[job.id,default:FilmstripThumbnail()].renderState.exported()
                            if self.wantedThumbnail(job.id) {self.queueStoredExportThumbnail(id:job.id,url:exportedURL)}
                            self.persistSettings()
                            if let ms=(r["export_ms"] as? NSNumber)?.intValue {
                                self.exportTimings.removeAll(where:{$0.id==job.id && $0.key==job.key})
                                let sizes=(r["sizes"] as? [String:NSNumber] ?? [:]).mapValues{$0.int64Value}
                                self.exportTimings.append(.init(key:job.key,id:job.id,settings:job.snapshot,ms:ms,sizes:sizes))
                                if self.exportTimings.count>50 {self.exportTimings.removeFirst()}
                            }
                            if self.filmstrip.selectedID==job.id && self.currentSnapshot==job.snapshot && self.timingKey==job.key {self.acceptSizes(r,exact:true)}
                            if let folder=r["folder"] as? String {self.lastOutput=URL(fileURLWithPath:folder)}
                            self.lastJPEG=exportedURL
                        }
                        return .success(exportedURL)
                    } catch {
                        DispatchQueue.main.async {self.filmstripThumbnails[job.id,default:FilmstripThumbnail()].renderState.exportActivity=nil}
                        return .failure(error)
                    }
            }
            let errors=zip(jobs,results).compactMap{job,result -> String? in
                if case .failure(let error)=result {return (job.virtualCopy?.displayName(for:job.source) ?? job.source.lastPathComponent)+": "+error.localizedDescription};return nil
            }
            let outputs=results.compactMap{try? $0.get()}
            DispatchQueue.main.async {
                self.exporting=false
                self.startBackgroundPreview()
                for job in jobs {self.filmstripThumbnails[job.id,default:FilmstripThumbnail()].renderState.exportActivity=nil}
                self.notices.reportSave(outputs:outputs,folder:url,errors:errors)
                if !outputs.isEmpty {
                    NSWorkspace.shared.open(url)
                    if requestedPicker && jobs.count==1,let output=outputs.first {
                        NSWorkspace.shared.open([output],withApplicationAt:URL(fileURLWithPath:"/System/Applications/Preview.app"),configuration:NSWorkspace.OpenConfiguration())
                    }
                }
            }
        }
    }

}

final class SliderNavigation:ObservableObject {
    struct Entry {
        let get:()->Double
        let set:(Double)->Void
        let baseline:ClosedRange<Double>
        var range:ClosedRange<Double>
        let step:Double
        let field:SliderDraftField?
        let readout:((Double)->Void)?
    }
    private struct ScrollSession {
        let name:String
        let owner:UUID?
        let entry:Entry
        var accumulator:HorizontalSliderAccumulator
    }
    private var scrollSession:ScrollSession?
    private let scrollUpdates=SliderInputCoalescer()
    private let scrollIdle=PreviewDebouncer()

    @Published var selected:String?
    @Published var scrollTarget:String?
    @Published private(set) var adaptiveRanges=AdaptiveSliderRanges.load()
    var invalidTypedValue:((String)->Void)?
    var outputNames:[String]=[]
    var adjustmentsVisible=true
    var presentationActive=false
    var dragOwner:(()->UUID?)?
    var updateDraft:((SliderDraftField,Double)->Void)?
    var finishDraft:(()->Void)?
    var selectionColor:Color {UITheme.color("slider.thumb")}
    private var entries:[String:Entry]=[:]
    let nativeRegions=SliderHitRegions()
    let rowRegions=SliderHitRegions()
    let filmstripRegions=SliderHitRegions()
    let previewRegions=SliderHitRegions()
    private var monitor:Any?
    private let basic=["Exposure","Contrast","Highlights","Shadows","Saturation","Vibrance","Warmth offset","Tint offset"]
    private let expert=["RAW exposure","Preserve highlights","Maximum adjustment","Wavelet noise threshold","Median filter passes","Red CA scale","Blue CA scale","Hue saturation","Hue luminance","Hue rotation","Sharpen","Smoothing"]
    var order:[String] {(adjustmentsVisible ? basic+expert:[])+outputNames}
    var selectedValue:Double? {selected.flatMap{entries[$0]?.get()}}
    func effectiveRange(_ name:String,baseline:ClosedRange<Double>,current:Double?=nil)->ClosedRange<Double> {
        adaptiveRanges.range(for:name,baseline:baseline,current:current.flatMap{SliderTypedInput.value($0,for:name)})
    }
    private func includeRange(_ name:String,value:Double,baseline:ClosedRange<Double>) {
        guard SliderTypedInput.value(value,for:name) != nil else{return}
        var next=adaptiveRanges
        if next.include(value,for:name,baseline:baseline) {
            adaptiveRanges=next;next.save()
        }
    }
    func register(_ name:String,value:Binding<Double>,range:ClosedRange<Double>,step:Double,field:SliderDraftField?=nil,readout:((Double)->Void)?=nil) {
        // Imported values and previously edited photos can lie outside the
        // standard range. Keep them reachable until explicitly reset.
        includeRange(name,value:value.wrappedValue,baseline:range)
        entries[name]=Entry(get:{value.wrappedValue},set:{value.wrappedValue=$0},baseline:range,
                            range:effectiveRange(name,baseline:range,current:value.wrappedValue),step:step,field:field,readout:readout ?? entries[name]?.readout)
    }
    @discardableResult func enterTypedValue(_ name:String,to requested:Double)->Double? {
        finishScroll()
        guard var entry=entries[name] else{return nil}
        guard let value=SliderTypedInput.value(requested,for:name) else {
            invalidTypedValue?(SliderTypedInput.invalidMessage(for:name));return nil
        }
        includeRange(name,value:value,baseline:entry.baseline)
        entry.range=effectiveRange(name,baseline:entry.baseline,current:value)
        entries[name]=entry
        if entry.get() != value {entry.set(value)}
        return value
    }
    func reset(_ name:String,to value:Double) {
        finishScroll()
        guard var entry=entries[name] else{return}
        var next=adaptiveRanges
        if next.reset(name) {adaptiveRanges=next;next.save()}
        entry.range=entry.baseline;entries[name]=entry
        if entry.get() != value {entry.set(value)}
    }
    func finishScroll() {
        guard let session=scrollSession else{return}
        scrollIdle.cancel()
        // Flush while the original owner and field are still valid.
        if session.owner==dragOwner?() {scrollUpdates.flush()}
        else {scrollUpdates.cancel()}
        scrollSession=nil
        (nativeRegions.view(session.name) as? SelectableNSSlider)?.endScrollTracking()
        guard session.owner==dragOwner?() else{return}
        if session.entry.field != nil,updateDraft != nil {finishDraft?()}
        else if abs(session.entry.get()-session.accumulator.value)>1e-12 {session.entry.set(session.accumulator.value)}
    }
    private func advanceScroll(name:String,entry:Entry,delta:Double) {
        if scrollSession?.name != name || scrollSession?.owner != dragOwner?() {
            finishScroll()
            scrollSession=ScrollSession(name:name,owner:dragOwner?(),entry:entry,
                accumulator:HorizontalSliderAccumulator(value:entry.get(),range:entry.range))
        }
        guard var session=scrollSession else{return}
        let previous=session.accumulator.value
        let next=session.accumulator.advance(delta)
        scrollSession=session
        scrollIdle.schedule(delay:0.14){[weak self] in self?.finishScroll()}
        guard abs(next-previous)>1e-12 else{return}
        (nativeRegions.view(name) as? SelectableNSSlider)?.showScrollValue(next)
        scrollUpdates.submitDeferred(next){[weak self] value in
            guard let self=self,let active=self.scrollSession,active.owner==self.dragOwner?() else{return}
            if let field=active.entry.field {self.updateDraft?(field,value)}
            active.entry.readout?(value)
        }
    }
    func adjust(_ name:String,to requested:Double) {
        guard let entry=entries[name] else{return}
        let value=max(entry.range.lowerBound,min(entry.range.upperBound,requested))
        if abs(entry.get()-value)>1e-12 {entry.set(value)}
    }
    func select(_ name:String) {if selected != name {selected=name}}
    /// A first mouse-down only selects; a subsequent mouse-down can track.
    func selectForClick(_ name:String)->Bool {
        let alreadySelected=selected==name
        select(name)
        return alreadySelected
    }
    private func hoveredSlider(_ event:NSEvent)->String? {
        guard let window=event.window ?? NSApp.keyWindow else{return nil}
        // Scroll-wheel event coordinates may reflect an earlier cursor
        // position. Query the window's live cursor location instead.
        let point=window.mouseLocationOutsideOfEventStream
        return nativeRegions.hit(window:window,point:point,orderedNames:order)
            ?? rowRegions.hit(window:window,point:point,orderedNames:order)
    }
    func repairSelection() {
        if let session=scrollSession,!order.contains(session.name) {finishScroll()}
        if let current=selected,order.contains(current){return}
        selected=order.first
    }
    func move(_ delta:Int) {
        let list=order
        guard !list.isEmpty else{return}
        let index=selected.flatMap{list.firstIndex(of:$0)} ?? (delta>0 ? -1:list.count)
        let next=max(0,min(list.count-1,index+delta))
        selected=list[next];scrollTarget=list[next]
    }
    func install() {
        guard monitor==nil else{return}
        monitor=NSEvent.addLocalMonitorForEvents(matching:[.scrollWheel,.keyDown,.mouseMoved]){[weak self] event in
            guard !StaticCarouselWindow.owns(event),let self=self,NSApp.modalWindow==nil,NSApp.keyWindow?.attachedSheet==nil,NSApp.keyWindow?.sheetParent==nil else{return event}
            if self.presentationActive {self.finishScroll();return event}
            if event.type == .mouseMoved {
                // Only a real pointer movement selects a slider. The
                // highlight changes without mutating the photo or starting
                // a render, and an active gesture retains its original target.
                guard self.scrollSession==nil,NSEvent.pressedMouseButtons==0 else{return event}
                if let window=event.window ?? NSApp.keyWindow,
                   self.filmstripRegions.hit(window:window,point:event.locationInWindow,orderedNames:["Filmstrip"])==nil,
                   self.previewRegions.hit(window:window,point:event.locationInWindow,orderedNames:["Preview"])==nil,
                   let hovered=self.hoveredSlider(event) {
                    self.select(hovered)
                }
                return event
            }
            if event.type == .keyDown {
                self.finishScroll()
                guard event.modifierFlags.intersection([.command,.control,.option]).isEmpty else{return event}
                if let responder=NSApp.keyWindow?.firstResponder as? NSTextView,responder.isEditable{return event}
                if (event.keyCode==123 || event.keyCode==124), let name=self.selected, let entry=self.entries[name] {
                    if event.modifierFlags.contains(.shift) {return event}
                    let amount=entry.step*10
                    self.adjust(name,to:entry.get()+(event.keyCode==124 ? amount:-amount));return nil
                }
                if event.keyCode==126 || event.keyCode==125 {
                    // Inline curve graph consumes arrows for its own point editing.
                    if (NSApp.keyWindow?.firstResponder as? GraphTrackingView)?.hasPointSelection==true {return event}
                    self.move(event.keyCode==126 ? -1:1)
                    return nil
                }
                return event
            }
            if let window=event.window ?? NSApp.keyWindow,
               (self.filmstripRegions.hit(window:window,point:window.mouseLocationOutsideOfEventStream,orderedNames:["Filmstrip"]) != nil ||
                self.previewRegions.hit(window:window,point:window.mouseLocationOutsideOfEventStream,orderedNames:["Preview"]) != nil) {
                self.finishScroll();return event
            }
            let input=SliderScrollInput(event)
            // End packets often have no movement. Never apply momentum to
            // the photo or swallow an unrelated vertical wheel gesture.
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) || event.momentumPhase != [] {
                if let session=self.scrollSession {
                    if event.momentumPhase == [],input.horizontal != 0 {
                        self.advanceScroll(name:session.name,entry:session.entry,delta:input.horizontal)
                    }
                    self.finishScroll();return nil
                }
                return event.momentumPhase != [] && input.isHorizontal ? nil:event
            }
            if event.phase.contains(.began) {self.finishScroll()}
            if let session=self.scrollSession {
                // Unphased wheel ticks can change direction or target without
                // an explicit gesture end. Phased trackpads retain ownership.
                if event.phase == [] && (!input.isHorizontal || self.hoveredSlider(event).map({$0 != session.name}) == true) {
                    self.finishScroll()
                } else {
                    self.advanceScroll(name:session.name,entry:session.entry,delta:input.horizontal);return nil
                }
            }
            guard input.isHorizontal else{return event}
            if let hovered=self.hoveredSlider(event) {self.select(hovered)}
            guard let name=self.selected,self.order.contains(name),let entry=self.entries[name] else{return event}
            self.advanceScroll(name:name,entry:entry,delta:input.horizontal)
            return nil
        }
    }
    func remove(){finishScroll();if let m=monitor{NSEvent.removeMonitor(m);monitor=nil}}
}

struct ContinuousSlider: NSViewRepresentable {
    @Binding var value:Double
    let range:ClosedRange<Double>
    let title:String
    var hueSector:Int?=nil
    let navigation:SliderNavigation
    let onSelect:()->Bool
    let onAdjust:(Double)->Void
    var liveEdit:SliderDraftField?=nil
    var onDragReadout:(Double)->Void={_ in}
    final class Coordinator: NSObject {
        var parent:ContinuousSlider
        let updates=SliderInputCoalescer()
        private var pendingValue:Double?
        private var owner:UUID?
        private var field:SliderDraftField?
        init(_ parent:ContinuousSlider){self.parent=parent}
        @objc func changed(_ sender:NSSlider) {
            if let slider=sender as? SelectableNSSlider,slider.isTrackingEdit {
                if pendingValue==nil {owner=parent.navigation.dragOwner?();field=parent.liveEdit}
                pendingValue=sender.doubleValue
                // Native pointer movement already happened. Defer the draft
                // callback to the next run-loop turn, never publish the model
                // synchronously from the mouseDragged action.
                updates.submitDeferred(sender.doubleValue){[weak self] value in
                    guard let self=self,self.owner==self.parent.navigation.dragOwner?() else{return}
                    if let field=self.field {self.parent.navigation.updateDraft?(field,value)}
                    self.parent.onDragReadout(value)
                }
            } else {
                finish()
                _ = parent.onSelect()
                parent.onAdjust(sender.doubleValue)
            }
        }
        func finish() {
            guard let value=pendingValue else{return}
            guard owner==parent.navigation.dragOwner?() else{pendingValue=nil;updates.cancel();return}
            updates.flush()
            pendingValue=nil
            if field != nil,parent.navigation.updateDraft != nil {
                parent.navigation.finishDraft?()
            } else {parent.onAdjust(value)}
        }
    }
    func makeCoordinator()->Coordinator { Coordinator(self) }
    func makeNSView(context:Context)->SelectableNSSlider {
        let slider=SelectableNSSlider(value:value,minValue:range.lowerBound,maxValue:range.upperBound,target:context.coordinator,action:#selector(Coordinator.changed(_:)))
        slider.isContinuous=true;slider.controlSize = .small;slider.focusRingType = .none;slider.setPalette(for:title,hueSector:hueSector);slider.didSelect=onSelect
        slider.setAccessibilityHelp(AdjustmentHelp.text(title))
        slider.didFinishTracking = {[weak coordinator=context.coordinator] in coordinator?.finish()}
        navigation.nativeRegions.register(title,view:slider)
        return slider
    }
    func updateNSView(_ slider:SelectableNSSlider,context:Context) {
        if context.coordinator.parent.title != title {
            context.coordinator.parent.navigation.nativeRegions.unregister(context.coordinator.parent.title,view:slider)
        }
        context.coordinator.parent=self
        navigation.nativeRegions.register(title,view:slider)
        slider.didSelect=onSelect
        slider.setPalette(for:title,hueSector:hueSector)
        let help=AdjustmentHelp.text(title)
        if slider.accessibilityHelp() != help {slider.setAccessibilityHelp(help)}
        if slider.minValue != range.lowerBound {slider.minValue=range.lowerBound}
        if slider.maxValue != range.upperBound {slider.maxValue=range.upperBound}
        // Never let a delayed SwiftUI reconciliation snap a live thumb back.
        if !slider.isTrackingEdit,!slider.isScrollTracking,abs(slider.doubleValue-value)>1e-10 {slider.doubleValue=value}
    }
    static func dismantleNSView(_ slider:SelectableNSSlider,coordinator:Coordinator) {
        coordinator.updates.cancel()
        coordinator.parent.navigation.nativeRegions.unregister(coordinator.parent.title,view:slider)
    }
}
struct SliderRowRegion:NSViewRepresentable {
    let title:String
    let registry:SliderHitRegions
    var pointing=true
    typealias Anchor=SliderRowHoverAnchor
    func makeNSView(context:Context)->Anchor {
        let view=Anchor()
        view.name=title;view.registry=registry;view.pointing=pointing
        registry.register(title,view:view)
        return view
    }
    func updateNSView(_ view:Anchor,context:Context) {
        if view.name != title || view.registry !== registry {
            view.registry?.unregister(view.name,view:view)
            view.name=title;view.registry=registry
        }
        view.pointing=pointing
        registry.register(title,view:view)
    }
    static func dismantleNSView(_ view:Anchor,coordinator:()) {
        view.registry?.unregister(view.name,view:view)
    }
}
private struct AdjustmentHelpButton:View {
    let title:String
    @State private var showingHelp=false
    var body:some View {
        Button {showingHelp.toggle()} label:{
            Image(systemName:"questionmark.circle")
                .font(.system(size:11,weight:.medium))
                .foregroundStyle(UITheme.color("text.secondary"))
                .frame(width:18,height:18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusEffectDisabled().pointingCursor()
        .accessibilityLabel("Help for "+title)
        .help(AdjustmentHelp.text(title))
        .popover(isPresented:$showingHelp,arrowEdge:.leading) {
            VStack(alignment:.leading,spacing:7) {
                Text(title).font(.headline)
                Text(AdjustmentHelp.text(title)).font(.callout).fixedSize(horizontal:false,vertical:true)
            }.padding(14).frame(width:260,alignment:.leading)
        }
    }
}
struct Knob: View {
    @EnvironmentObject var navigation:SliderNavigation
    let title: String
    @Binding var value: Double
    var liveEdit:SliderDraftField?=nil
    let range: ClosedRange<Double>
    var multiplier = 100.0
    var suffix = "%"
    var defaultValue = 0.0
    var hueSector:Int?=nil
    @State private var draft=""
    @FocusState private var editing:Bool
    var wholeUnits:Bool {multiplier != 1 || ["JPEG quality","AVIF quality","Target display peak","Gain map downsample","Gain map quality","Median filter passes","Wavelet noise threshold"].contains(title)}
    var step:Double {(wholeUnits ? 1:0.01)/multiplier}
    private var effectiveRange:ClosedRange<Double> {navigation.effectiveRange(title,baseline:range,current:value)}
    private func format(_ value:Double)->String {
        SliderValueReadout.format(value,multiplier:multiplier,wholeUnits:wholeUnits)
    }
    var formatted:String {format(value)}
    private func registerNavigation() {
        navigation.register(title,value:$value,range:range,step:step,field:liveEdit,readout:{next in
            if !editing {let text=format(next);if draft != text {draft=text}}
        })
    }
    func commit() {
        let raw=draft.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:",",with:".")
        if draft != formatted {
            registerNavigation()
            if let number=Double(raw) {
                navigation.enterTypedValue(title,to:number/multiplier)
            } else {
                navigation.invalidTypedValue?(SliderTypedInput.invalidMessage(for:title))
            }
        }
        draft=formatted
    }
    var body: some View {
        VStack(alignment:.leading, spacing:1) {
            HStack(spacing:4) {
                Text(title)
                    .font(.system(size:13,weight:.regular))
                    .foregroundStyle(navigation.selected==title ? navigation.selectionColor:UITheme.color("text.secondary"))
                AdjustmentHelpButton(title:title)
                Spacer(minLength:0)
                Button {
                    navigation.select(title);registerNavigation()
                    navigation.reset(title,to:defaultValue)
                    draft=format(defaultValue);editing=false
                } label: {
                    Image(systemName:"arrow.counterclockwise").font(.system(size:10,weight:.medium))
                }.buttonStyle(.plain).focusEffectDisabled().pointingCursor().foregroundStyle(abs(value-defaultValue)<0.000001 && effectiveRange==range ? UITheme.color("text.secondary").opacity(0.45) : UITheme.color("slider.thumb"))
                 .accessibilityLabel("Reset "+title)
                 .help("Reset value and slider range")
                TextField(title,text:$draft).labelsHidden().textFieldStyle(.plain)
                    .font(.system(size:13).monospacedDigit()).multilineTextAlignment(.trailing)
                    .foregroundStyle(editing ? UITheme.color("text.primary"):UITheme.color("text.secondary"))
                    .padding(.vertical,2)
                    .background(editing ? UITheme.color("overlay.ink").opacity(0.08):Color.clear,in:RoundedRectangle(cornerRadius:3))
                    .frame(width:max(wholeUnits ? 43:53,min(90,CGFloat(formatted.count)*8+8))).focused($editing)
                    .onSubmit {commit();editing=false}
                    .onChange(of:editing){_,active in if active {navigation.select(title);draft=formatted} else {commit()}}
                    .accessibilityLabel(title+" value")
                if !suffix.isEmpty {Text(suffix).font(.caption2).foregroundStyle(UITheme.color("text.secondary"))}
            }
            ContinuousSlider(value:$value,range:effectiveRange,title:title,hueSector:hueSector,navigation:navigation,onSelect:{navigation.selectForClick(title)},onAdjust:{navigation.adjust(title,to:$0)},liveEdit:liveEdit,onDragReadout:{next in
                if !editing {let text=format(next);if draft != text {draft=text}}
            }).frame(height:18).accessibilityLabel(title)
        }
        .padding(5)
        .background(navigation.selected==title ? navigation.selectionColor.opacity(0.10):Color.clear,in:RoundedRectangle(cornerRadius:6))
        .background(SliderRowRegion(title:title,registry:navigation.rowRegions,pointing:!editing).allowsHitTesting(false))
        // The entire highlighted row, including its padding and label,
        // is a slider target for hover selection and trackpad adjustment.
        .contentShape(Rectangle())
        .pointingCursor(allowed:!editing)
        .id(title)
        .onAppear {registerNavigation();draft=formatted}
        .onChange(of:value){_,_ in registerNavigation();if !editing {draft=formatted}}
        .onChange(of:liveEdit){_,_ in registerNavigation()}
    }
}
struct ContentView: View {
    @ObservedObject var m:Model
    @StateObject private var updater=AppUpdater()
    @StateObject private var referencePhoto=ReferencePhotoStore(fallback:{url in
        // Use an independent low-priority RAW decoder when ImageIO cannot
        // display the source (for example, an unsupported camera RAW).
        guard let worker=try? Worker(quality:.utility) else{return nil}
        let defaults=AdvancedSettings.defaults.dictionary
        let response=try? worker.request(["op":"load","path":url.path,"advanced":defaults,
                                          "original_options":defaults["raw_options"]!])
        return (response?["original_image"] as? PreviewBitmap).map{bitmapImage($0.image)}
    })
    @StateObject private var navigation=SliderNavigation()
    @State private var scopeStore=ScopeStore()
    @AppStorage("photoScopeMode") private var scopeMode:PhotoScopeMode = .histogram
    @AppStorage("photoScopeHeight") private var storedScopeHeight=0.0
    @State private var scopeResizeStart:Double?
    @State private var scopeDragHeight:Double?
    @State private var hueSector=0
    @State private var cropSession=CropDraftSession()
    @State private var baseline: LearnedBaseline?
    @State private var graphRevision=0
    @State private var curvesTab=0
    @State private var curvesLogarithmic=false
    @State private var curvesRGBChannel = -1
    @State private var filmstripDropTargeted=false
    @AppStorage("filmstripThumbnailHeight") private var storedFilmstripHeight=FilmstripSizing.initial
    @State private var filmstripResizeStart:Double?
    @AppStorage("editorPanelWidth") private var storedEditorPanelWidth=EditorPanelSizing.initial
    @State private var editorPanelResizeStart:Double?
    @State private var editorPanelDragWidth:Double?
    @FocusState private var exportFocused:Bool
    @State private var initialExportFocusApplied=false
    private var filmstripHeight:CGFloat {CGFloat(FilmstripSizing.clamped(storedFilmstripHeight))}
    typealias SidebarMode=EditorSidebarMode
    @State private var sidebarMode:SidebarMode = .edit
    @State private var sidebarBeforeCrop:(SidebarMode,PhotoScopeMode)?
    private var displayedSidebarMode:SidebarMode {sidebarMode.displayed(browsingSources:m.browsingSources)}
    private var rightPanelVisible:Bool {
        EditorPanelSizing.isVisible(editor:displayedSidebarMode.isVisible,cropping:m.cropEditing,presentation:m.imageFullscreen)
    }
    var body: some View {
        VStack(spacing:0) {
            if !m.imageFullscreen {
                outputToolbar.overlay(alignment:.leading) {
                    Button {m.sourcesVisible.toggle()} label:{
                        Image(systemName:"sidebar.left").frame(width:26,height:28)
                    }.buttonStyle(.plain).padding(.leading,77).disabled(m.cropEditing)
                     .help("Show or hide sources").accessibilityLabel("Toggle sources")
                }
                Divider()
            }
            GeometryReader {geo in
                if m.imageFullscreen {
                    previewArea
                } else {
                    let showSources=m.sourcesVisible && !m.cropEditing
                    let available=Double(geo.size.width)-(showSources ? 205:0)
                    let width=EditorPanelSizing.clamped(editorPanelDragWidth ?? storedEditorPanelWidth,available:available)
                    HStack(spacing:0) {
                        if showSources {
                            SourcePanel(model:m,browser:m.cameraBrowser,sync:m.cameraSync).frame(width:204)
                            Divider()
                        }
                        if m.browsingSources {
                            SourceBrowserView(model:m,sync:m.cameraSync,browser:m.cameraBrowser)
                                .overlay(alignment:.top){PreviewNoticeOverlay(center:m.notices)}
                        } else {
                            previewArea.frame(maxWidth:.infinity)
                            if rightPanelVisible {
                                editorPanelResizeHandle(width:width,available:available)
                                rightPanel(learned:baseline).frame(width:width)
                            }
                        }
                    }
                }
            }
            if !m.imageFullscreen {
                filmstripResizeHandle
                filmstripPanel
            }
        }.frame(minWidth:m.imageFullscreen ? 320:1100,minHeight:m.imageFullscreen ? 140:max(620,filmstripHeight+404))
         .background(UITheme.color("window.chrome"))
         .foregroundStyle(UITheme.color("text.primary"))
         .background(RememberWindowPlacement().allowsHitTesting(false))
         .background(WindowFileDrop(onTarget:{window,point in
             let hovering=window.flatMap { window in point.flatMap { viewerDropLocation(in:window,point:$0) } } != nil
             if rawDropTargeted != hovering {rawDropTargeted=hovering}
         },onDrop:handleWindowDrop))
         .ignoresSafeArea(.container,edges:.top)
         .defaultFocus($exportFocused,true)
         .onChange(of:m.ready,initial:true){_,ready in
             if ready && !initialExportFocusApplied {
                 initialExportFocusApplied=true
                 DispatchQueue.main.async {exportFocused=true}
             }
         }
         .preferredColorScheme(.dark)
         .tint(UITheme.color("window.accent"))
         .accentColor(UITheme.color("window.accent"))
         .onChange(of:displayedSidebarMode){_,_ in updateOutputNavigation()}
         .onChange(of:m.cropEditing){_,active in
             navigation.presentationActive=active || m.imageFullscreen
             if active {
                 // Keep the user's selection independent of temporary crop layout.
                 if sidebarBeforeCrop==nil {sidebarBeforeCrop=(sidebarMode,scopeMode)}
             } else {
                 if let previous=sidebarBeforeCrop {
                     sidebarMode=previous.0;scopeMode=previous.1;sidebarBeforeCrop=nil
                 }
                 cropSession.clear();updateOutputNavigation()
             }
         }
         .onChange(of:m.filmstrip.selectedID,initial:true){_,id in
             if m.cropEditing {m.cancelCropEditor();cropSession.clear()}
             referencePhoto.activate(owner:id,reference:m.reference(for:id),visible:m.referenceVisible(for:id))
         }
         .onChange(of:m.reference(for:m.filmstrip.selectedID)) {_,reference in
             referencePhoto.activate(owner:m.filmstrip.selectedID,reference:reference,visible:m.referenceVisible(for:m.filmstrip.selectedID))
         }
         .onChange(of:m.referenceVisible(for:m.filmstrip.selectedID)) {_,visible in
             referencePhoto.activate(owner:m.filmstrip.selectedID,reference:m.reference(for:m.filmstrip.selectedID),visible:visible)
         }
         .onChange(of:m.imageFullscreen){_,active in
             navigation.presentationActive=active || m.cropEditing
             if !active {updateOutputNavigation()}
         }
         .onReceive(NotificationCenter.default.publisher(for:NSWindow.didEnterFullScreenNotification)){m.presentationDidEnterNative($0)}
         .onReceive(NotificationCenter.default.publisher(for:NSWindow.didExitFullScreenNotification)){m.presentationDidExitNative($0)}
         .onChange(of:m.historyRevision){_,_ in graphRevision+=1}
         .environmentObject(navigation)
         .focusedSceneObject(m)
         .sheet(item:$updater.releaseDialog) {status in
             ReleaseDialog(status:status)
         }
         .sheet(isPresented:$m.showingCameraImport) {
             CameraImportSheet(finish:m.finishCameraImport,sync:m.cameraSync,browser:m.cameraBrowser)
         }
         .alert("Connect " + (m.reconnectDevice ?? "device"),isPresented:Binding(
             get:{m.reconnectDevice != nil},set:{if !$0 {m.reconnectDevice=nil}})) {
             Button("OK",role:.cancel){m.reconnectDevice=nil}
         } message: {
             Text("Connect the device containing the original and select the photo again to import it. Saved previews are still available.")
         }
         .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didMountNotification)) {
             if let url=$0.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
                  m.volumeAvailabilityChanged(url,mounted:true)
             }
         }
         .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didUnmountNotification)) {
             if let url=$0.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
                  m.volumeAvailabilityChanged(url,mounted:false)
             }
         }
         .onReceive(Timer.publish(every:2,on:.main,in:.common).autoconnect()){_ in m.checkMissingPhotos()}
         .onReceive(NotificationCenter.default.publisher(for:NSApplication.willTerminateNotification)){_ in m.flushSettings();updater.cleanUp()}
         .handlesExternalEvents(preferring:["*"],allowing:["*"])
         .onOpenURL {url in m.start();if url.isFileURL {_=m.queueRawFiles([url])}else{m.openBrowserReview(url)}}
         .onAppear {
             UITheme.shared.start { [weak m] message in m?.showError(message) }
             m.cropApplyAction={ [weak m, cropSession] in
                 if let crop=cropSession.currentCrop {m?.applyCrop(crop)}
             }
             m.start()
             referencePhoto.activate(owner:m.filmstrip.selectedID,reference:m.reference(for:m.filmstrip.selectedID),visible:m.referenceVisible(for:m.filmstrip.selectedID))
             m.installSpaceMonitor(referenceAvailable:{[weak referencePhoto,weak m] in
                 guard let referencePhoto=referencePhoto,let m=m else{return false}
                 return referencePhoto.activeOwner==m.filmstrip.selectedID && referencePhoto.photo != nil && !m.cropEditing && (m.imageFullscreen || !m.referenceVisible(for:m.filmstrip.selectedID))
             })
             m.flushScrollAdjustment={[weak navigation] in navigation?.finishScroll()}
             navigation.dragOwner={[weak m] in m?.filmstrip.selectedID}
             navigation.updateDraft={[weak m] field,value in m?.updateSliderDraft(field,value:value)}
             navigation.finishDraft={[weak m] in m?.finishSliderDraft()}
             navigation.invalidTypedValue={[weak m] message in m?.showError(message)}
             m.onDragScope={[weak scopeStore] input in scopeStore?.setDragInput(input)}
             m.installHistoryMonitor();navigation.install();updateOutputNavigation()
         }
         .onDisappear { navigation.finishScroll();m.flushScrollAdjustment=nil;m.finishSliderDraft();m.onDragScope=nil;m.cropApplyAction=nil;m.removeSpaceMonitor();m.removeHistoryMonitor();navigation.remove() }
    }
    func selectSidebar(_ requested:SidebarMode) {
        guard !m.browsingSources else{return}
        let mode=sidebarMode.toggling(requested)
        if mode == .curves && baseline==nil {
            do {baseline=try LearnedBaseline.load()}
            catch {m.showError(error.localizedDescription);return}
        }
        sidebarMode=mode
    }
    private func handleFileDrop(_ urls:[URL])->Bool {
        let files=urls.filter{$0.isFileURL}
        guard !files.isEmpty else{return false}
        if files.count==1,let url=files.first {
            if ExportedPhotoImport.isSettingsFile(url) {
                guard !m.busy && !m.exporting else{return false}
                m.importSettings(from:url)
                return true
            }
        }
        let directories=files.filter { $0.hasDirectoryPath || (try? $0.resourceValues(forKeys:[.isDirectoryKey]).isDirectory)==true }
        let photos=files.filter {url in
            guard PhotoSource.isPhoto(url) else{return false}
            return (try? url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile)==true
        }
        if !directories.isEmpty {m.addFolders(directories,open:photos.isEmpty)}
        return m.queueRawFiles(photos) || !directories.isEmpty
    }
    var filmstripResizeHandle:some View {
        ZStack {
            UITheme.color("window.chrome")
            Capsule().fill(UITheme.color("overlay.ink").opacity(0.25)).frame(width:36,height:2)
        }.frame(height:8)
         .overlay(alignment:.top){Rectangle().fill(UITheme.color("overlay.ink").opacity(0.12)).frame(height:1).allowsHitTesting(false)}
         .contentShape(Rectangle())
         .gesture(DragGesture(minimumDistance:0,coordinateSpace:.global)
            .onChanged {value in
                if filmstripResizeStart==nil {filmstripResizeStart=storedFilmstripHeight}
                storedFilmstripHeight=FilmstripSizing.resized(from:filmstripResizeStart ?? storedFilmstripHeight,verticalDrag:Double(value.translation.height))
            }
            .onEnded {_ in filmstripResizeStart=nil})
         .onHover{inside in if inside {NSCursor.resizeUpDown.set()} else {NSCursor.arrow.set()}}
         .accessibilityElement(children:.ignore)
         .accessibilityLabel("Filmstrip thumbnail height")
         .accessibilityValue("\(Int(filmstripHeight)) points")
         .accessibilityAdjustableAction {direction in
            switch direction {
            case .increment:storedFilmstripHeight=FilmstripSizing.clamped(storedFilmstripHeight+8)
            case .decrement:storedFilmstripHeight=FilmstripSizing.clamped(storedFilmstripHeight-8)
            @unknown default:break
            }
         }
         .help("Drag vertically to resize thumbnails (50–256 pixels)")
    }
    var filmstripPanel:some View {
        NativeFilmstrip(store:m.filmstripPresentation,height:filmstripHeight,
        onSelect:{id,selection in m.openCarouselItem(id,selection:selection)},
        onScrollActivity:{active in m.setFilmstripScrolling(active)},
        onPrefetch:{ids in m.setFilmstripViewport(ids)},
        onDrop:handleFileDrop,onDropTargeted:{filmstripDropTargeted=$0},regions:navigation.filmstripRegions)
        .equatable().frame(height:filmstripHeight+44)
         .frame(maxWidth:.infinity,alignment:.leading)
         .background(UITheme.color("window.chrome"))
         .overlay {Rectangle().strokeBorder(filmstripDropTargeted ? UITheme.color("overlay.ink"):Color.clear,lineWidth:2).allowsHitTesting(false)}
         .accessibilityIdentifier("PhotoFilmstrip")
    }
    var previewArea:some View {
        livePane.padding([.top,.bottom,.leading],m.imageFullscreen ? 0:12)
            .padding(.trailing,EditorPanelSizing.viewerTrailingPadding(sidebarVisible:rightPanelVisible,presentation:m.imageFullscreen))
            .frame(minHeight:140)
    }
    private func pillSegment(_ title:String,symbol:String?=nil,selected:Bool,action:@escaping()->Void)->some View {
        Button(action:action) {
            Group {
                if let symbol {
                    Image(systemName:symbol).font(.system(size:14)).accessibilityLabel(title)
                } else {
                    Text(title).font(.system(size:12,weight:selected ? .semibold:.regular))
                }
            }.lineLimit(1).frame(maxWidth:.infinity)
                .padding(.vertical,5)
                .background {
                    if selected {Capsule().fill(UITheme.color("overlay.ink").opacity(0.19))}
                }
                .contentShape(Capsule())
        }.buttonStyle(.plain).focusEffectDisabled().pointingCursor()
         .accessibilityAddTraits(selected ? .isSelected : [])
    }
    private func panelSegment(_ title:String,mode:SidebarMode)->some View {
        pillSegment(title,selected:displayedSidebarMode == mode){selectSidebar(mode)}
    }
    private var formatSelector:some View {
        HStack(spacing:2) {
            pillSegment("JPEG",selected:m.advanced.outputFamily=="JPEG"){m.setOutputFamily("JPEG")}
            pillSegment("AVIF",selected:m.advanced.outputFamily=="AVIF"){m.setOutputFamily("AVIF")}
        }.padding(2)
         .background(UITheme.color("overlay.ink").opacity(0.075),in:Capsule())
         .frame(width:112)
         .accessibilityElement(children:.contain)
         .accessibilityLabel("Format")
         .help("Choose JPEG or AVIF. Each format retains its own output settings.")
    }
    var panelSelector:some View {
        HStack(spacing:2) {
            panelSegment(!m.browsingSources && m.curvesTouched ? "Curves •":"Curves",mode:.curves)
            panelSegment(!m.browsingSources && m.advanced.outputIsHDR ? "HDR •":"HDR",mode:.hdr)
            panelSegment(!m.browsingSources && m.advanced.hasEditAdjustments(m.controls) ? "Edit •":"Edit",mode:.edit)
            pillSegment("Photo info",symbol:"info.circle",selected:displayedSidebarMode == .info){selectSidebar(.info)}
                .frame(width:31).help("Show photo metadata and saved Studio settings")
        }.padding(2)
         .background(UITheme.color("overlay.ink").opacity(0.075),in:Capsule())
         .frame(width:225)
         .accessibilityElement(children:.contain)
         .accessibilityLabel("Panel")
         .help(m.browsingSources ? "Open a photo for editing to use these panels." :
               "Choose a right-hand panel. Click the active panel again to hide it, including the scope. Dots indicate enabled HDR output, non-default Edit adjustments, or Curves modified since loading/resetting the preset.")
    }
    private func editorPanelResizeHandle(width:Double,available:Double)->some View {
        ZStack {
            UITheme.color("window.chrome")
            Capsule().fill(UITheme.color("overlay.ink").opacity(0.25)).frame(width:2,height:36)
        }.frame(width:EditorPanelSizing.dividerWidth)
         .contentShape(Rectangle())
         .gesture(DragGesture(minimumDistance:1,coordinateSpace:.global)
            .onChanged {value in
                if editorPanelResizeStart==nil {editorPanelResizeStart=width}
                editorPanelDragWidth=EditorPanelSizing.resized(from:editorPanelResizeStart ?? width,horizontalDrag:Double(value.translation.width),available:available)
            }
            .onEnded {value in
                storedEditorPanelWidth=EditorPanelSizing.resized(from:editorPanelResizeStart ?? width,horizontalDrag:Double(value.translation.width),available:available)
                editorPanelResizeStart=nil
                editorPanelDragWidth=nil
            })
         .onHover{inside in if inside {NSCursor.resizeLeftRight.set()} else {NSCursor.arrow.set()}}
         .accessibilityElement(children:.ignore)
         .accessibilityLabel("Editing panel width")
         .accessibilityValue("\(Int(width)) points")
         .accessibilityAdjustableAction {direction in
            switch direction {
            case .increment:storedEditorPanelWidth=EditorPanelSizing.clamped(width+16,available:available)
            case .decrement:storedEditorPanelWidth=EditorPanelSizing.clamped(width-16,available:available)
            @unknown default:break
            }
         }
         .help("Drag horizontally to resize the editing panel")
    }
    private var scopeHeader:some View {
        HStack(spacing:8) {
            Text("SCOPE").font(.caption2.weight(.semibold)).foregroundStyle(UITheme.color("text.secondary"))
            Picker("Scope",selection:$scopeMode) {
                ForEach(PhotoScopeMode.allCases){mode in Text(mode.rawValue).tag(mode)}
            }.labelsHidden().controlSize(.small).focusEffectDisabled().pointingCursor()
             .frame(maxWidth:165)
             .help("Choose a pinned live image scope for the editing panel. Scopes measure the display-referred SDR rendition.")
            Spacer(minLength:0)
            if scopeMode != .none {
                PreviewScopeModeBadge(m:m,draftIndicator:m.draftIndicator)
                    .font(.caption2).foregroundStyle(UITheme.color("text.secondary")).lineLimit(1)
            }
        }.padding(.horizontal,ScopePanelLayout.horizontalInset).frame(height:ScopePanelLayout.headerHeight)
    }
    private func scopeResizeHandle(height:Double,available:Double)->some View {
        ZStack {
            UITheme.color("window.chrome")
            Capsule().fill(UITheme.color("overlay.ink").opacity(0.25)).frame(width:36,height:2)
        }.frame(height:ScopePanelLayout.resizeHandleHeight)
         .contentShape(Rectangle())
         .gesture(DragGesture(minimumDistance:0,coordinateSpace:.global)
            .onChanged {value in
                if scopeResizeStart==nil {scopeResizeStart=height}
                scopeDragHeight=ScopePanelLayout.plotHeight(available:available,visible:true,preferred:max(ScopePanelLayout.minimumPlotHeight,(scopeResizeStart ?? height)+value.translation.height))
            }
            .onEnded {_ in
                if let scopeDragHeight {storedScopeHeight=scopeDragHeight}
                scopeResizeStart=nil;scopeDragHeight=nil
            })
         .onHover {inside in if inside {NSCursor.resizeUpDown.set()} else {NSCursor.arrow.set()}}
         .accessibilityElement(children:.ignore)
         .accessibilityLabel("Scope height")
         .accessibilityValue("\(Int(height)) points")
         .accessibilityAdjustableAction {direction in
             switch direction {
             case .increment:storedScopeHeight=ScopePanelLayout.plotHeight(available:available,visible:true,preferred:height+8)
             case .decrement:storedScopeHeight=ScopePanelLayout.plotHeight(available:available,visible:true,preferred:max(ScopePanelLayout.minimumPlotHeight,height-8))
             @unknown default:break
             }
         }
         .help("Drag vertically to resize the scope")
    }
    private func rightPanel(learned:LearnedBaseline?)->some View {
        GeometryReader {geo in
            let plotHeight=ScopePanelLayout.plotHeight(available:geo.size.height,visible:scopeMode != .none,preferred:scopeDragHeight ?? storedScopeHeight)
            let remaining=max(1,geo.size.height-ScopePanelLayout.headerHeight-plotHeight-(scopeMode == .none ? 0:ScopePanelLayout.resizeHandleHeight)-1)
            VStack(spacing:0) {
                scopeHeader
                if scopeMode != .none {
                    PhotoScopePlot(mode:scopeMode,input:m.scopeInput,hasPhoto:m.filmstrip.selectedID != nil,store:scopeStore,isComparing:m.showsOriginal)
                        .frame(height:plotHeight)
                        .padding(.horizontal,ScopePanelLayout.horizontalInset)
                    scopeResizeHandle(height:plotHeight,available:geo.size.height)
                }
                Divider()
                if sidebarMode == .info {
                    let id=m.filmstripCenterID
                    let thumbnail=id.flatMap{m.filmstripThumbnails[$0]}
                    PhotoInfoPanel(original:m.filmstrip.entry(id:id)?.source,export:thumbnail?.exportedURL,
                                   revision:thumbnail?.exportRevision ?? 0).id(id)
                } else if sidebarMode == .curves,let learned=learned {
                    if remaining<340 {
                        ScrollView(.vertical,showsIndicators:false) {
                            curvesPanel(learned).frame(height:340)
                        }
                    } else {
                        curvesPanel(learned)
                    }
                } else {
                    adjustmentsSidebar
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
        }.background(UITheme.color("window.chrome"))
    }
    func curvesPanel(_ learned:LearnedBaseline)->some View {
        let original=learned.forProfile(defaultProfile:m.advanced.isDefault)
        return BaselineEditor(original:original,advanced:m.advanced,enabled:$m.advanced.areCurvesEnabled,tab:$curvesTab,logarithmic:$curvesLogarithmic,rgbChannel:$curvesRGBChannel,onApply:{updated in
            var next=m.advanced
            guard updated.activeProfile==next.activeProfile else{return}
            if next.isDefault {
                next.defaultToneEdits=updated.toneEdits;next.defaultToneIn=updated.toneIn;next.defaultToneOut=updated.toneOut
                next.defaultCoefficients=updated.coefficients;next.defaultToneBezier=updated.toneBezier
            } else {
                next.toneEdits=updated.toneEdits;next.toneIn=updated.toneIn;next.toneOut=updated.toneOut
                next.coefficients=updated.coefficients;next.toneBezier=updated.toneBezier
            }
            m.advanced=next
        })
        .id("\(m.filmstrip.selectedID?.uuidString ?? "")-\(m.advanced.activeProfile)-\(graphRevision)")
        .frame(minHeight:340,maxHeight:.infinity)
    }
    var adjustmentsSidebar:some View {
                ScrollViewReader { proxy in
                ScrollView(.vertical,showsIndicators:false) {
                    VStack(alignment:.leading,spacing:ScopePanelLayout.headerToSectionSpacing) {
                        if sidebarMode == .hdr {
                            hdrSettingsPanel
                        } else {
                        HStack(spacing:8) {
                            Text("ADJUSTMENTS").font(.caption2.weight(.semibold)).foregroundStyle(UITheme.color("text.secondary"))
                            FlatSwitch(title:"Enable Adjustments",isOn:$m.advanced.areAdjustmentsEnabled)
                                .pointingCursor()
                                .help("Enable or bypass all Edit adjustments without losing their values or individual switches.")
                            Spacer()
                            Button("Reset All") {
                                m.resetAll();graphRevision+=1
                            }.controlSize(.small).focusEffectDisabled().pointingCursor()
                        }.frame(height:ScopePanelLayout.headerHeight)
                        VStack(alignment:.leading,spacing:ScopePanelLayout.sectionSpacing) {
                            section("LIGHT · RELATIVE OFFSETS", "sun.max",adjustment:.light) {
                                Knob(title:"Exposure",value:$m.controls.exposure,liveEdit:.controls(\.exposure),range:-2...2,multiplier:1,suffix:" EV")
                                Knob(title:"Contrast",value:$m.controls.contrast,liveEdit:.controls(\.contrast),range:-0.5...0.5)
                                Knob(title:"Highlights",value:$m.controls.highlights,liveEdit:.controls(\.highlights),range:-1.5...1.5,multiplier:1,suffix:" EV")
                                Knob(title:"Shadows",value:$m.controls.shadows,liveEdit:.controls(\.shadows),range:-1.5...1.5,multiplier:1,suffix:" EV")
                            }
                            section("COLOR", "paintpalette",adjustment:.color) {
                                Knob(title:"Saturation",value:$m.controls.saturation,liveEdit:.controls(\.saturation),range:0...0.8,defaultValue:Controls().saturation)
                                Knob(title:"Vibrance",value:$m.controls.vibrance,liveEdit:.controls(\.vibrance),range:0...1.5,defaultValue:Controls().vibrance)
                                Knob(title:"Warmth offset",value:$m.controls.warmth,liveEdit:.controls(\.warmth),range:-1...1)
                                Knob(title:"Tint offset",value:$m.controls.tint,liveEdit:.controls(\.tint),range:-1...1)
                            }
                            advancedControls
                        }
                        }
                    }.padding(.horizontal,ScopePanelLayout.horizontalInset).padding(.bottom,16)
                }
                .onChange(of:navigation.scrollTarget){_,target in
                    if let target=target {withAnimation(.easeOut(duration:0.15)){proxy.scrollTo(target,anchor:.center)}}
                }
                }
                .id(sidebarMode)
                .frame(maxWidth:.infinity)
    }

    var outputControlNames:[String] {
        guard displayedSidebarMode == .hdr && m.advanced.outputIsHDR else{return []}
        let mapping=["Highlight boost","Maximum headroom","RAW scene scale","Highlight threshold","Transition width"]
        return m.advanced.outputFamily=="JPEG" ? mapping+["Target display peak","Gain map downsample","Gain map quality","Gain map gamma"]:mapping
    }
    func updateOutputNavigation() {
        navigation.outputNames=outputControlNames
        navigation.adjustmentsVisible=displayedSidebarMode == .edit
        navigation.repairSelection()
    }
    private var jpegQualityPicker:some View {
        let current=Int(min(100,max(1,m.advanced.jpegQuality.rounded())))
        let values=Set(stride(from:10,through:100,by:10)).union([current]).sorted()
        return Picker("JPEG quality",selection:Binding(
            get:{current},
            set:{m.advanced.jpegQuality=Double($0)}
        )) {
            ForEach(values,id:\.self){quality in Text("Q\(quality)").tag(quality)}
        }.labelsHidden().frame(width:67).controlSize(.small).focusEffectDisabled().pointingCursor()
         .help("JPEG encoder quality from 1 to 100. Higher values preserve more detail.")
    }
    private var avifQuantizerPicker:some View {
        let values=Set(stride(from:0,through:60,by:10))
            .union([63,m.advanced.avifQuantizer]).sorted(by:>)
        return Picker("AVIF quantizer",selection:$m.advanced.avifQuantizer) {
            ForEach(values,id:\.self){quantizer in Text("QP \(quantizer)").tag(quantizer)}
        }.labelsHidden().frame(width:67).controlSize(.small).focusEffectDisabled().pointingCursor()
         .help("AV1 encoder quantizer from 0 to 63. Lower values preserve more detail.")
    }
    var chromaPicker:some View {
        Group {
            if m.advanced.outputSelection=="avif_sdr" {
                Picker("AVIF chroma",selection:Binding(get:{m.advanced.avifChroma ?? "420"},set:{m.advanced.avifChroma=$0})) {
                    Text("4:2:0").tag("420");Text("4:2:2").tag("422");Text("4:4:4").tag("444")
                }.pointingCursor().help("AVIF chroma sampling")
            } else {
                Picker("JPEG chroma",selection:$m.advanced.jpegSubsampling) {
                    Text("4:4:4").tag(0);Text("4:2:2").tag(1);Text("4:2:0").tag(2)
                }.pointingCursor().help("JPEG chroma sampling")
            }
        }.labelsHidden().frame(width:80).controlSize(.small)
    }
    var resolutionControls:some View {
        CropLiveReader(live:cropSession.live) {draft in
                let actual=m.outputDimensions(for:draft ?? m.advanced.cropSelection)
                let fields=m.resolutionChoice == -1 ? m.requestedDimensions:actual
                HStack(spacing:5) {
                        Picker("Resolution",selection:Binding(get:{m.resolutionChoice},set:{m.setResolution($0)})) {
                            Text("0.7K").tag(720);Text("1K").tag(960)
                            Text("2K").tag(1920);Text("4K").tag(3840);Text("8K").tag(7680)
                            Text("Native").tag(20000);Text("Custom").tag(-1)
                        }.labelsHidden().frame(width:88).controlSize(.small).focusEffectDisabled().pointingCursor()
                        TextField("Width",value:Binding(get:{fields.0},set:{m.changeDimension($0,width:true)}),format:.number.grouping(.never))
                            .textFieldStyle(.roundedBorder).frame(width:54).monospacedDigit().help("Output fit-box width in pixels")
                        Text("×").foregroundStyle(UITheme.color("text.secondary"))
                        TextField("Height",value:Binding(get:{fields.1},set:{m.changeDimension($0,width:false)}),format:.number.grouping(.never))
                            .textFieldStyle(.roundedBorder).frame(width:54).monospacedDigit().help("Output fit-box height in pixels")
                }.fixedSize(horizontal:true,vertical:false)
                 .help("Actual output: \(actual.0) × \(actual.1) pixels")
        }
    }
    var outputSelectors:some View {
        HStack(spacing:6) {
            formatSelector
            if m.advanced.outputFamily=="JPEG" {
                jpegQualityPicker
                chromaPicker
                jpegEncodingChecks
            } else {
                Picker("AVIF format / bit depth",selection:Binding(get:{m.advanced.avifFormatChoice},set:{choice in
                    var next=m.advanced;next.avifFormatChoice=choice;m.advanced=next
                })) {
                    ForEach(AVIFFormatChoice.allCases,id:\.self) {choice in
                        Text(choice.rawValue).tag(choice)
                    }
                }.labelsHidden().frame(width:120).controlSize(.small).pointingCursor()
                 .help("Choose 8-bit SDR, 10-bit SDR or 10-bit PQ HDR AVIF.")
                let sdr=m.advanced.outputSelection=="avif_sdr"
                if sdr {avifEncodingControls}
                if !sdr || !(m.advanced.avifLossless ?? false) {
                    avifQuantizerPicker
                    if sdr {chromaPicker}
                }
            }
        }.fixedSize(horizontal:true,vertical:false).focusEffectDisabled()
    }
    private func photoToolPill(_ title:String,icon:String,selected:Bool,iconOnly:Bool=false)->some View {
        Group {
            if iconOnly {Label(title,systemImage:icon).labelStyle(.iconOnly)}
            else {Label(title,systemImage:icon)}
        }
            .font(.system(size:12,weight:.medium))
            .padding(.horizontal,8).frame(height:28)
            .background(UITheme.color("overlay.ink").opacity(selected ? 0.25:0.06),in:Capsule())
            .contentShape(Capsule())
    }
    var photoTools:some View {
        HStack(spacing:5) {
                Button {
                    if (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.command) {m.resetCrop()}
                    else if m.cropEditing {
                        if let crop=cropSession.currentCrop {m.applyCrop(crop)}
                    } else if m.beginCropEditor() {
                        sidebarBeforeCrop=(sidebarMode,scopeMode)
                        cropSession.commit(m.advanced.cropSelection)
                    }
                } label:{
                    photoToolPill("Crop",icon:"crop",selected:m.cropEditing)
                }.buttonStyle(.plain).focusEffectDisabled().pointingCursor()
                 .disabled(!m.ready || m.exporting)
                 .help((m.cropEditing ? "Apply crop and straighten":"Crop and straighten image") + ". ⌘-click to reset crop, straighten and rotation.")
                 .accessibilityAddTraits(m.cropEditing ? .isSelected:[])
                EyeHoldButton(enabled:m.originalPhoto != nil,onHold:m.setEyeHeld)
                AuxiliaryMapButton(source:m.auxiliarySourceURL,hdrStrength:$m.controls.hdr)
                Button {
                    guard let id=m.filmstrip.selectedID else{return}
                    let visible = !m.referenceVisible(for:id)
                    referencePhoto.activate(owner:id,reference:m.reference(for:id),visible:!visible)
                    referencePhoto.setVisible(visible,for:id)
                    m.setReferenceVisibility(visible,for:id)
                } label:{
                    photoToolPill("Reference",icon:"rectangle.split.2x1",selected:referenceOwnerMatches && m.referenceVisible(for:m.filmstrip.selectedID),iconOnly:true)
                }.buttonStyle(.plain).focusEffectDisabled().pointingCursor(allowed:m.filmstrip.selectedID != nil)
                 .disabled(m.filmstrip.selectedID==nil)
                 .accessibilityLabel("Reference")
                 .accessibilityAddTraits(referenceOwnerMatches && m.referenceVisible(for:m.filmstrip.selectedID) ? .isSelected:[])
                 .help(m.filmstrip.selectedID==nil ? "Select a photo to enable its reference pane." : "Show or hide the left reference pane for this photo. Drop an image there to attach it; hold ⌃Space when a reference is hidden.")
        }.fixedSize(horizontal:true,vertical:false)
    }
    var exportControls:some View {
        HStack(spacing:12) {
            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
               !version.isEmpty {
                Button {updater.releaseDialog = .checking(version)} label:{
                    Text("v\(version)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(UITheme.color("text.secondary"))
                        .frame(height:28).contentShape(Rectangle())
                }.buttonStyle(.plain).focusEffectDisabled().pointingCursor()
                 .accessibilityLabel("Installed version \(version), check for updates")
                 .help("Check GitHub for a newer version of Storage Saver Studio")
            }
            FlatSwitch(title:"HDR display",isOn:Binding(get:{m.effectiveHDRDisplay},set:{m.hdrDisplay=$0}),showsTitle:true).pointingCursor()
                .help("Hold H to temporarily disable HDR display; release to restore the previous setting.")
            panelSelector.disabled(m.cropEditing || m.browsingSources)
            // One visual pill with independently accessible Save and menu actions.
            HStack(spacing:0) {
                Button {m.export()} label:{
                    ZStack {
                        Text("Save").font(.system(size:13,weight:.medium)).opacity(m.exporting ? 0:1)
                        if m.exporting {
                            HStack(spacing:6) {
                                ProgressView().controlSize(.small)
                                Text("\(m.exportCompleted)/\(m.exportTotal)").monospacedDigit()
                            }.font(.system(size:13,weight:.medium))
                             .accessibilityLabel("Processed \(m.exportCompleted) of \(m.exportTotal) photos")
                        }
                    }
                        .padding(.horizontal,14)
                        .frame(height:28)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain).pointingCursor()
                    .controlSize(.regular)
                    .focusable(true)
                    .focused($exportFocused)
                    .disabled(!m.ready || m.exporting || m.cropEditing)
                    .help("Save selected photos (⌘S)")
                Rectangle().fill(UITheme.color("overlay.ink").opacity(0.20))
                    .frame(width:1,height:16)
                    .allowsHitTesting(false)
                Menu {
                    let scopes=m.batchExportScopes
                    Button("Set Save Path…"){m.setSavePath()}
                    Divider()
                    Button("Save All"){m.export(scope:.all)}
                        .disabled(!scopes.contains(.all))
                    Button("Save all except rejected (X)"){m.export(scope:.excludingRejected)}
                        .disabled(!scopes.contains(.excludingRejected))
                    Button("Save All (P)icked ♥"){m.export(scope:.picked)}
                        .disabled(!scopes.contains(.picked))
                    Button("Save As…"){m.export(chooseDestination:true)}
                        .disabled(!m.ready || m.cropEditing)
                } label:{
                    Image(systemName:"chevron.down")
                        .font(.system(size:10,weight:.semibold))
                        .frame(width:25,height:28)
                        .contentShape(Rectangle())
                        .accessibilityLabel("Save options")
                }
                .menuStyle(.borderlessButton).pointingCursor()
                .menuIndicator(.hidden)
                .controlSize(.regular)
                .fixedSize()
                .disabled(m.exporting)
                .help("Save options")
            }
            .foregroundStyle(UITheme.color("overlay.ink"))
            .background(UITheme.color("save.pill"),in:Capsule())
            .fixedSize()
        }.fixedSize(horizontal:true,vertical:false).focusEffectDisabled()
    }
    var jpegEncodingChecks:some View {
        HStack(spacing:8) {
            EncoderCheckbox(title:"Opt.",fullName:"Optimized",detail:"Optimize JPEG Huffman tables to reduce file size without changing image quality.",
                            isOn:Binding(get:{m.advanced.jpegOptimize ?? true},set:{m.advanced.jpegOptimize=$0}))
            EncoderCheckbox(title:"Prog.",fullName:"Progressive",detail:"Encode JPEG in multiple scans so it appears progressively as it loads.",
                            isOn:Binding(get:{m.advanced.jpegProgressive ?? false},set:{m.advanced.jpegProgressive=$0}))
        }.fixedSize()
    }
    private var avifEncodingControls:some View {
        HStack(spacing:6) {
            EncoderPopup<Int>(fullName:"AV1 speed",detail:"Higher speeds encode faster. Lower speeds spend more time compressing the image.",
                              options:[("Fastest",10),("Fast",8),("Balanced",6),("Slow",4)],
                              selection:Binding(get:{m.advanced.avifSpeed ?? 8},set:{m.advanced.avifSpeed=$0}))
            EncoderCheckbox(title:"Lossless",fullName:"Lossless AV1",detail:"Use full-resolution RGB at the selected bit depth with lossless AV1 compression.",
                            isOn:Binding(get:{m.advanced.avifLossless ?? false},set:{m.advanced.avifLossless=$0}))
        }.fixedSize()
    }
    var outputToolbar:some View {
        ViewThatFits(in:.horizontal) {
            HStack(spacing:12) {
                outputSelectors
                Divider().frame(height:28)
                resolutionControls
                Divider().frame(height:28)
                photoTools
                toolbarDragSpace(minLength:8)
                updateButton
                exportControls
            }
            VStack(spacing:6) {
                HStack(spacing:12) {
                    outputSelectors
                    Divider().frame(height:28)
                    resolutionControls
                    toolbarDragSpace(minLength:0)
                }
                HStack(spacing:12) {
                    photoTools
                    toolbarDragSpace(minLength:0)
                    updateButton
                    exportControls
                }
            }
        }.padding(.leading,111).padding(.trailing,15).padding(.vertical,5).background(UITheme.color("window.chrome"))
         .onAppear{updater.start()}
         .onChange(of:m.advanced.outputSelection){_,_ in updateOutputNavigation()}
    }
    private var updateButton:some View {
        UpdateToolbarButton(updater:updater,canRestart: !m.exporting && !m.cropEditing,flush:m.flushSettings)
            .controlSize(.regular).focusEffectDisabled()
    }
    // Use a dedicated blank region for window dragging, never the editor controls.
    private func toolbarDragSpace(minLength:CGFloat)->some View {
        Spacer(minLength:minLength).frame(height:28)
            .contentShape(Rectangle()).gesture(WindowDragGesture())
    }
    var hdrSettingsPanel:some View {
        VStack(alignment:.leading,spacing:18) {
            HStack(spacing:8) {
                Text("HDR").font(.caption2.weight(.semibold)).foregroundStyle(UITheme.color("text.secondary"))
                Toggle("Enable HDR",isOn:Binding(get:{m.advanced.outputIsHDR},set:{enabled in
                    m.setOutputVariant(m.advanced.outputFamily=="JPEG" ? (enabled ? "jpeg_hdr":"jpeg_sdr"):(enabled ? "avif_pq":"avif_sdr"))
                })).labelsHidden().toggleStyle(.switch).controlSize(.small).focusEffectDisabled().pointingCursor()
                    .help("Enable or disable HDR output for the current format.")
                Spacer()
                Button("Reset All") {m.resetHDR()}
                    .controlSize(.small).focusEffectDisabled().pointingCursor()
                    .help("Reset HDR mapping and gain-map settings for the current output family; keep edits, output format and HDR enable state.")
            }.frame(height:ScopePanelLayout.headerHeight)
            if m.advanced.outputIsHDR {
                section("HDR MAPPING","sun.horizon") {
                    Knob(title:"Highlight boost",value:$m.controls.hdr,liveEdit:.controls(\.hdr),range:0.1...1.8,defaultValue:1)
                    Knob(title:"Maximum headroom",value:$m.advanced.headroom,liveEdit:.advanced(\.headroom),range:1.1...8,multiplier:1,suffix:"×",defaultValue:4)
                    Knob(title:"RAW scene scale",value:$m.advanced.sceneScale,liveEdit:.advanced(\.sceneScale),range:1...8,multiplier:1,suffix:"×",defaultValue:4)
                    Knob(title:"Highlight threshold",value:$m.advanced.threshold,liveEdit:.advanced(\.threshold),range:0.05...2,multiplier:1,suffix:"",defaultValue:0.65)
                    Knob(title:"Transition width",value:$m.advanced.transition,liveEdit:.advanced(\.transition),range:0.05...2,multiplier:1,suffix:"",defaultValue:0.35)
                }
                if m.advanced.outputFamily=="JPEG" {
                    section("GAIN MAP ENCODING","slider.horizontal.3") {
                        Picker("Ultra HDR preset",selection:$m.advanced.encoderPreset) {
                            Text("Realtime").tag(0);Text("Best quality").tag(1)
                        }.focusEffectDisabled().pointingCursor()
                            .help("Choose faster Ultra HDR encoding or the higher-quality encoder preset.")
                        Toggle("RGB gain map",isOn:$m.advanced.multiChannel).focusEffectDisabled().pointingCursor()
                            .help("Store separate gain values for RGB instead of a single luminance gain. Can better preserve HDR color at a larger file size.")
                        Knob(title:"Target display peak",value:$m.advanced.displayNits,liveEdit:.advanced(\.displayNits),range:203...10000,multiplier:1,suffix:" nits",defaultValue:812)
                        Knob(title:"Gain map downsample",value:$m.advanced.mapScale,liveEdit:.advanced(\.mapScale),range:1...128,multiplier:1,suffix:"×",defaultValue:4)
                        Knob(title:"Gain map quality",value:$m.advanced.mapQuality,liveEdit:.advanced(\.mapQuality),range:0...100,multiplier:1,suffix:"",defaultValue:85)
                        Knob(title:"Gain map gamma",value:$m.advanced.mapGamma,liveEdit:.advanced(\.mapGamma),range:0.01...10,multiplier:1,suffix:"",defaultValue:1)
                    }
                    section("CONTENT BOOST","sun.max") {
                        HStack {
                            Toggle("Min content boost",isOn:Binding(get:{m.advanced.minContentBoost != nil},set:{m.advanced.minContentBoost=$0 ? 1:nil})).focusEffectDisabled().pointingCursor()
                                .help("Override the minimum content boost used when encoding gain-map values. Off allows the encoder to choose from the image.")
                            if m.advanced.minContentBoost != nil {
                                TextField("Min content boost",value:Binding(get:{m.advanced.minContentBoost ?? 1},set:{m.advanced.minContentBoost=max(0.001,$0)}),format:.number.precision(.fractionLength(0...3))).frame(width:65)
                            }
                        }
                        HStack {
                            Toggle("Max content boost",isOn:Binding(get:{m.advanced.maxContentBoost != nil},set:{m.advanced.maxContentBoost=$0 ? 4:nil})).focusEffectDisabled().pointingCursor()
                                .help("Override the maximum content boost used when encoding gain-map values. Off allows the encoder to choose from the image.")
                            if m.advanced.maxContentBoost != nil {
                                TextField("Max content boost",value:Binding(get:{m.advanced.maxContentBoost ?? 4},set:{m.advanced.maxContentBoost=max(0.001,$0)}),format:.number.precision(.fractionLength(0...3))).frame(width:65)
                            }
                        }
                        Text("Off = automatic gain-map recommendation").font(.caption2).foregroundStyle(UITheme.color("text.secondary"))
                    }
                } else {
                    Text("AVIF stores highlights directly in 10-bit PQ.").font(.caption).foregroundStyle(UITheme.color("text.secondary"))
                }
            } else {
                Text("Turn on the switch above to reveal HDR controls.").font(.caption).foregroundStyle(UITheme.color("text.secondary"))
            }
        }
    }

    private func hueSectorRow(_ sectors:Range<Int>)->some View {
        HStack(spacing:2) {
            ForEach(sectors,id:\.self){sector in
                Button {hueSector=sector} label:{
                    ZStack {
                        Circle().strokeBorder(hueSector==sector ? UITheme.color("overlay.ink"):Color.clear,lineWidth:1.5)
                            .frame(width:22,height:22)
                        Circle().fill(Color(nsColor:PhotoAdjustmentSliderCell.Palette.hueSectorColors[sector]))
                            .frame(width:16,height:16)
                            .overlay {Circle().strokeBorder(UITheme.color("overlay.ink").opacity(0.12),lineWidth:0.5)}
                    }.frame(width:22,height:26).contentShape(Rectangle())
                }.buttonStyle(.plain).focusEffectDisabled().pointingCursor()
                 .help("Hue angle \(sector*30)°")
                 .accessibilityLabel("Hue angle \(sector*30) degrees")
                 .accessibilityAddTraits(hueSector==sector ? .isSelected:[])
            }
        }.fixedSize(horizontal:true,vertical:false)
    }
    private var hueSectorPicker:some View {
        ViewThatFits(in:.horizontal) {
            hueSectorRow(0..<12)
            VStack(alignment:.leading,spacing:2) {
                hueSectorRow(0..<6)
                hueSectorRow(6..<12)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
         .accessibilityElement(children:.contain)
         .accessibilityLabel("Individual hue range")
    }

    var advancedControls: some View {
        Group {
            if !m.sourceIsRendered {section("RAW DEVELOPMENT", "camera.aperture",adjustment:.raw) {
                Text("RAW changes re-develop the original (several seconds).").font(.caption).foregroundStyle(UITheme.color("text.secondary"))
                RAWDevelopmentPopupRow(advanced:$m.advanced)
                Toggle("Auto brightness",isOn:$m.advanced.autoBright).focusEffectDisabled().pointingCursor()
                    .help(RAWDevelopmentChoices.autoBrightnessHelp)
                Knob(title:"RAW exposure",value:$m.advanced.rawEV,liveEdit:.advanced(\.rawEV),range:-2...3,multiplier:1,suffix:" EV")
                Knob(title:"Preserve highlights",value:$m.advanced.rawPreserve,liveEdit:.advanced(\.rawPreserve),range:0...1)
                Knob(title:"Maximum adjustment",value:$m.advanced.rawMaximum,liveEdit:.advanced(\.rawMaximum),range:0...1,defaultValue:0.75)
                Knob(title:"Wavelet noise threshold",value:$m.advanced.noise,liveEdit:.advanced(\.noise),range:0...1000,multiplier:1,suffix:"")
                Knob(title:"Median filter passes",value:$m.advanced.median,liveEdit:.advanced(\.median),range:0...5,multiplier:1,suffix:"")
                Knob(title:"Red CA scale",value:$m.advanced.caRed,liveEdit:.advanced(\.caRed),range:0.98...1.02,multiplier:1000,suffix:"‰",defaultValue:1)
                Knob(title:"Blue CA scale",value:$m.advanced.caBlue,liveEdit:.advanced(\.caBlue),range:0.98...1.02,multiplier:1000,suffix:"‰",defaultValue:1)
            }
            }
            section("INDIVIDUAL COLOR RANGES", "paintpalette",adjustment:.hue) {
                Text("12 interpolated OKLab hue sectors. Zero is unchanged.").font(.caption).foregroundStyle(UITheme.color("text.secondary"))
                hueSectorPicker
                .onChange(of:hueSector){_,v in
                    navigation.register("Hue saturation",value:$m.advanced.hueSaturation[v],range:-1...2,step:0.01,field:.advanced(\.hueSaturation[v]))
                    navigation.register("Hue luminance",value:$m.advanced.hueLuminance[v],range:-0.25...0.25,step:0.01,field:.advanced(\.hueLuminance[v]))
                    navigation.register("Hue rotation",value:$m.advanced.hueShift[v],range:-60...60,step:0.01,field:.advanced(\.hueShift[v]))
                }
                Knob(title:"Hue saturation",value:$m.advanced.hueSaturation[hueSector],liveEdit:.advanced(\.hueSaturation[hueSector]),range:-1...2,hueSector:hueSector)
                Knob(title:"Hue luminance",value:$m.advanced.hueLuminance[hueSector],liveEdit:.advanced(\.hueLuminance[hueSector]),range:-0.25...0.25,hueSector:hueSector)
                Knob(title:"Hue rotation",value:$m.advanced.hueShift[hueSector],liveEdit:.advanced(\.hueShift[hueSector]),range:-60...60,multiplier:1,suffix:"°",hueSector:hueSector)
                Button("Reset all hue sectors") {
                    m.advanced.hueSaturation=Array(repeating:0,count:12)
                    m.advanced.hueLuminance=Array(repeating:0,count:12)
                    m.advanced.hueShift=Array(repeating:0,count:12)
                }.controlSize(.small).focusEffectDisabled().pointingCursor()
            }
            section("DETAIL", "viewfinder",adjustment:.detail) {
                Knob(title:"Sharpen",value:$m.advanced.sharpen,liveEdit:.advanced(\.sharpen),range:0...2)
                Knob(title:"Smoothing",value:$m.advanced.smooth,liveEdit:.advanced(\.smooth),range:0...1)
            }

        }
    }
    @State private var rawDropTargeted=false
    private var referenceDropEnabled:Bool {m.filmstrip.selectedID != nil && !m.cropEditing && !m.imageFullscreen}
    private var referenceOwnerMatches:Bool {referencePhoto.activeOwner != nil && referencePhoto.activeOwner==m.filmstrip.selectedID}
    private var referenceIsCurrent:Bool {referenceOwnerMatches}
    private var showsReference:Bool {
        referenceOwnerMatches && m.filmstripCenterID==m.filmstrip.selectedID && m.referenceVisible(for:m.filmstrip.selectedID) && !m.cropEditing && !m.imageFullscreen
    }

    private func viewerDropLocation(in window:NSWindow,point:NSPoint)->(x:CGFloat,width:CGFloat)? {
        guard let view=navigation.previewRegions.view("Viewer drop region"),
              view.window===window,!view.isHiddenOrHasHiddenAncestor else{return nil}
        let location=view.convert(point,from:nil)
        guard view.visibleRect.intersection(view.bounds).contains(location) else{return nil}
        return (location.x-view.bounds.minX,view.bounds.width)
    }

    private func handleWindowDrop(_ urls:[URL],window:NSWindow,point:NSPoint,optionHeld:Bool)->Bool {
        guard let location=viewerDropLocation(in:window,point:point) else{return handleFileDrop(urls)}
        // Settings drops keep their original behavior on either side.
        if urls.count==1,let url=urls.first {
            if ExportedPhotoImport.isSettingsFile(url) {
                return handleFileDrop(urls)
            }
        }
        switch LiveViewerDropTarget.route(x:location.x,width:location.width,referenceEnabled:referenceDropEnabled,optionHeld:optionHeld) {
        case .photos:return handleFileDrop(urls)
        case .reference:
            // The left pane is a single reference, not a batch import.
            guard urls.count==1,let url=urls.first,let owner=m.filmstrip.selectedID else{return handleFileDrop(urls)}
            guard PhotoSource.isPhoto(url) else{return handleFileDrop(urls)}
            referencePhoto.activate(owner:owner,reference:m.reference(for:owner),visible:m.referenceVisible(for:owner))
            return referencePhoto.load(url,for:owner,onSuccess:{[weak m] id,link in m?.setReference(link,for:id)},
                                       onFailure:{[weak m] message in m?.showError(message)})
        }
    }
    private var referencePane:some View {
        ZStack {
            UITheme.color("viewer.background")
            if let photo=referencePhoto.photo {
                ZoomablePreview(image:photo.image,reference:photo.image,hdr:false,
                    source:referencePhoto.activeOwner,controller:m.previewZoom,role:.reference)
                    .equatable()
                    .accessibilityLabel("Reference image: "+photo.source.lastPathComponent)
            }
            if referencePhoto.isLoading {
                ProgressView().controlSize(.small).padding(8).background(UITheme.color("window.chrome"),in:Capsule())
                    .accessibilityLabel("Loading reference image")
            } else if referencePhoto.photo==nil {
                VStack(spacing:8) {
                    Image(systemName:"rectangle.lefthalf.inset.filled").font(.system(size:32))
                    Text(m.filmstrip.selectedID==nil ? "Select a photo to compare":"Option-drop a reference here").font(.callout.weight(.semibold))
                    Text(m.filmstrip.selectedID==nil ? "Import a photo first, then Option-drop a reference on the left.":"Display only · not added to the carousel or export")
                        .font(.caption2).multilineTextAlignment(.center)
                }.foregroundStyle(UITheme.color("text.secondary")).padding(16)
                 .accessibilityElement(children:.combine)
            }
        }
        .overlay(alignment:.topLeading) {
            Text("REFERENCE"+(referencePhoto.photo.map{" · "+$0.source.lastPathComponent} ?? ""))
                .font(.caption2.weight(.semibold)).foregroundStyle(UITheme.color("text.secondary"))
                .lineLimit(1).truncationMode(.middle).padding(6)
                .background(UITheme.color("window.chrome")).padding(4)
                .allowsHitTesting(false)
        }
        .clipped()
    }
    private func editedImagePane(_ presentation:PreviewPresentation?)->some View {
        ZStack {
                UITheme.color("viewer.background")
                if m.cropEditing,let full=(m.showsOriginal ? m.originalPhoto:m.cropEditorImage ?? m.originalPhoto) {
                    CropCommittedReader(session:cropSession) {draft in
                        if let draft=draft {
                            CropEditorView(image:full,sourceSize:CGSize(width:max(2,m.rawWidth),height:max(2,m.rawHeight)),
                                session:cropSession,outputDimensions:{m.outputDimensions(for:$0)},
                                crop:Binding(get:{cropSession.draft ?? draft},set:{cropSession.commit($0)}),
                                onApply:{if let value=cropSession.currentCrop {m.applyCrop(value)}},
                                onCancel:{m.cancelCropEditor()})
                                .padding(8)
                        }
                    }
                } else if let presentation=presentation {
                    ZoomablePreview(image:presentation.image,reference:presentation.reference,hdr:presentation.hdr,source:presentation.source,controller:m.previewZoom,mode:presentation.mode,provisional:presentation.provisional)
                        .equatable()
                        .accessibilityLabel(presentation.provisional ? "Temporary photo preview":m.previewMode == .original ? "Original photo preview":m.previewMode == .encoded ? "Encoded file preview":"Adjustments preview")
                } else {
                    VStack(spacing:12) {
                        Image(systemName:"photo.on.rectangle.angled").font(.system(size:40))
                        if m.busy {Text(m.sourceIsRendered ? "Decoding image…":"Developing RAW…")}
                        else if !m.sizesPending {
                            Text("Drop file here")
                            Button("Import from Camera…") {m.openManualImport()}
                        }
                    }.foregroundStyle(UITheme.color("text.secondary"))
                }
            }
    }

    var livePane:some View {
        let presentation=m.currentPreviewPresentation
        return VStack(spacing:8) {
            GeometryReader {geometry in
                let width=max(0,geometry.size.width),height=max(0,geometry.size.height)
                let referenceWidth=showsReference ? width/2:0
                HStack(spacing:0) {
                    if showsReference {
                        referencePane.frame(width:referenceWidth,height:height)
                            .overlay(alignment:.trailing){Rectangle().fill(UITheme.color("window.divider")).frame(width:1)}
                    }
                    editedImagePane(presentation)
                        .overlay {
                            if m.showsReferenceComparison && referenceIsCurrent && m.filmstripCenterID==m.filmstrip.selectedID && !showsReference && !m.cropEditing && referencePhoto.photo != nil {
                                referencePane.allowsHitTesting(false)
                            }
                        }
                        .frame(width:width-referenceWidth,height:height).clipped()
                        .overlay(alignment:.top) {PreviewNoticeOverlay(center:m.notices)}
                }
                .frame(width:width,height:height)
                .contentShape(Rectangle())
                .overlay {
                    if rawDropTargeted {Rectangle().strokeBorder(UITheme.color("overlay.ink"),lineWidth:2).allowsHitTesting(false)}
                }
                .background(SliderRowRegion(title:"Viewer drop region",registry:navigation.previewRegions,pointing:false).allowsHitTesting(false))
            }
            .background(SliderRowRegion(title:"Preview",registry:navigation.previewRegions,pointing:false).allowsHitTesting(false))
            .clipShape(RoundedRectangle(cornerRadius:m.imageFullscreen ? 0:8))
            if !m.imageFullscreen {
                PreviewFooterBar(m:m,draftIndicator:m.draftIndicator).padding(.horizontal,6).padding(.vertical,3)
                    .background(UITheme.color("window.chrome"))
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    func section<V:View>(_ title:String,_ icon:String,adjustment:AdjustmentSection?=nil,@ViewBuilder content:()->V)->some View {
        VStack(alignment:.leading,spacing:10) {
            if let adjustment {
                HStack(spacing:6) {
                    Label(title,systemImage:icon).font(.caption2.weight(.semibold)).foregroundStyle(UITheme.color("text.primary"))
                    Spacer(minLength:0)
                    FlatSwitch(title:"Enable \(adjustment.name)",isOn:Binding(
                        get:{m.advanced.sectionEnabled(adjustment)},
                        set:{m.advanced.setSectionEnabled(adjustment,$0)}),compact:true)
                        .disabled(!m.advanced.areAdjustmentsEnabled)
                        .pointingCursor(allowed:m.advanced.areAdjustmentsEnabled)
                        .help("Enable or bypass \(adjustment.name) without losing its values.")
                }.frame(minHeight:16)
                content().opacity(m.advanced.sectionApplied(adjustment) ? 1:0.65)
            } else {
                Label(title,systemImage:icon).font(.caption2.weight(.semibold)).foregroundStyle(UITheme.color("text.primary"))
                content()
            }
        }.padding(12).background(UITheme.color("window.card"),in:RoundedRectangle(cornerRadius:10))
    }
}
private struct PreviewScopeModeBadge:View {
    let m:Model
    @ObservedObject var draftIndicator:PreviewDraftIndicator
    var body:some View {Text(m.previewMode == .original ? "Original":m.previewMode == .encoded ? "File · SDR":"Adjustments · SDR")}
}

private struct ProcessingStatus:View {
    let rendering:Bool
    @State private var delayed=false
    var body:some View {
        HStack(spacing:5) {
            if rendering && delayed {
                ProgressView().controlSize(.mini).accessibilityLabel("Processing image")
            }
            Circle().fill(rendering ? UITheme.color("status.busy"):UITheme.color("status.idle")).frame(width:10,height:10)
                .accessibilityLabel(rendering ? "Rendering":"Idle")
        }
        .task(id:rendering) {
            delayed=false
            guard rendering else{return}
            do {try await Task.sleep(for:.seconds(2))} catch {return}
            delayed=true
        }
    }
}

private struct PreviewFooterBar:View {
    @ObservedObject var m:Model
    @ObservedObject var draftIndicator:PreviewDraftIndicator
    var body:some View {previewFileSummary}
    func byteLabel(_ bytes:Int64)->String {
        if bytes>=1_000_000{return String(format:"%.2f MB",Double(bytes)/1_000_000)}
        return String(format:"%.0f KB",Double(bytes)/1000)
    }
    var outputFormatLabel:String {
        switch m.sizeFormat {
        case "jpeg_hdr":return "Ultra HDR JPEG"
        case "avif_sdr":return "AVIF"
        case "avif_pq":return "PQ HDR AVIF"
        default:return "JPEG"
        }
    }
    private func previewPill<Label:View>(_ mode:PhotoPreviewMode,enabled:Bool=true,@ViewBuilder label:()->Label)->some View {
        let selected=m.previewMode==mode
        return Button {m.selectPreview(mode)} label: {
            label().padding(.horizontal,8).padding(.vertical,4)
                .foregroundStyle(selected ? UITheme.color("text.primary"):UITheme.color("text.secondary"))
                .background(selected ? UITheme.color("overlay.ink").opacity(0.18):Color.clear,in:Capsule())
                .contentShape(Capsule())
        }.buttonStyle(.plain).focusEffectDisabled().pointingCursor()
         .accessibilityAddTraits(selected ? .isSelected:[])
         .disabled(!enabled || m.cropEditing || m.isShowingSwitchPreview)
    }
    var originalFileSummary:some View {
        let name=m.previewDisplayName
        let original=URL(fileURLWithPath:name).pathExtension.uppercased()
        return previewPill(.original,enabled:m.originalPhoto != nil && !m.isShowingSwitchPreview) {
            HStack(spacing:4) {
                if m.isShowingSwitchPreview {
                    Text(name).truncationMode(.middle)
                } else if m.originalBytes>0 {
                    Label("Original:",systemImage:"space").fixedSize(horizontal:true,vertical:false)
                    Text(name).truncationMode(.middle)
                    Text("· \(original.isEmpty ? "RAW":original) · \(byteLabel(m.originalBytes))").fixedSize(horizontal:true,vertical:false)
                } else {Text("Original —")}
            }.lineLimit(1).minimumScaleFactor(0.75)
        }.help("Click to view the original. Hold Space or Eye for a temporary comparison. "+name)
    }
    var outputFileSummary:some View {
        let output=m.isShowingSwitchPreview ? 0:(m.outputSizes[m.sizeFormat] ?? 0)
        let label=output>0 ? "\(outputFormatLabel) \((m.sizesExact && !draftIndicator.active) ? "":"≈ ")\(byteLabel(output))" : "\(outputFormatLabel) —"
        let sizeHelp=(m.sizesExact && !draftIndicator.active) ? "Measured output file size":"Estimated output file size"
        return HStack(spacing:6) {
            previewPill(.encoded,enabled:m.filmstrip.selectedID != nil) {
                Text(label).fixedSize(horizontal:true,vertical:false)
            }.help("Click to prefer the real JPEG/AVIF file preview at preview resolution. "+sizeHelp+(m.previewSelection.encodedReady ? "":" · Shows adjustments until the matching file is ready."))
             .accessibilityLabel("File preview, "+label)
             .contextMenu {
                 if let url=m.lastOutput {Button("Open Last Export Folder"){NSWorkspace.shared.open(url)}}
             }
            ProcessingStatus(rendering:m.busy || m.sizesPending || m.exporting || draftIndicator.active)
        }
    }
    var previewFileSummary:some View {
        HStack(spacing:4) {
                originalFileSummary.frame(maxWidth:.infinity,alignment:.leading)
                previewPill(.adjustments,enabled:m.filmstrip.selectedID != nil) {
                    Text("Adjustments Preview").fixedSize(horizontal:true,vertical:false)
                }.help("Uncompressed live adjustment preview, before JPEG or AVIF encoding.")
                outputFileSummary.frame(maxWidth:.infinity,alignment:.trailing)
        }.font(.caption2).foregroundStyle(UITheme.color("text.secondary")).lineLimit(1).minimumScaleFactor(0.75)
    }
}

final class GraphTrackingView:NSView {
    var begin:((CGPoint)->Void)?
    var drag:((CGPoint)->Void)?
    var end:(()->Void)?
    var arrow:((Double)->Void)?
    var deleteSelection:(()->Void)?
    var clearSelection:(()->Void)?
    var hasPointSelection=false
    override var isFlipped:Bool{true}
    override var acceptsFirstResponder:Bool{true}
    override func resignFirstResponder()->Bool {
        guard super.resignFirstResponder() else{return false}
        DispatchQueue.main.async { [weak self] in
            guard let self=self,self.window?.firstResponder !== self else{return}
            self.clearSelection?()
        }
        return true
    }
    func local(_ event:NSEvent)->CGPoint {convert(event.locationInWindow,from:nil)}
    override func mouseDown(with event:NSEvent) {
        window?.makeFirstResponder(self)
        begin?(local(event))
    }
    override func mouseDragged(with event:NSEvent) {drag?(local(event))}
    override func mouseUp(with event:NSEvent) {end?()}
    override func keyDown(with event:NSEvent) {
        if hasPointSelection,(event.keyCode==126 || event.keyCode==125) {
            arrow?((event.keyCode==126 ? 1.0:-1.0)*(event.modifierFlags.contains(.shift) ? 5:1))
        } else {super.keyDown(with:event)}
    }
}
struct GraphInteraction:NSViewRepresentable {
    let hasPointSelection:Bool
    let begin:(CGPoint)->Void
    let drag:(CGPoint)->Void
    let end:()->Void
    let arrow:(Double)->Void
    let deleteSelection:()->Void
    let clearSelection:()->Void
    func makeNSView(context:Context)->GraphTrackingView {GraphTrackingView()}
    func updateNSView(_ view:GraphTrackingView,context:Context) {
        view.hasPointSelection=hasPointSelection
        view.begin=begin;view.drag=drag;view.end=end;view.arrow=arrow
        view.deleteSelection=deleteSelection;view.clearSelection=clearSelection
    }
}

struct BaselineEditor: View {
    let original: LearnedBaseline
    let onApply:(AdvancedSettings)->Void
    @Binding var enabled:Bool
    @Binding var tab:Int
    @Binding var logarithmic:Bool
    @Binding var rgbChannel:Int
    @State private var draft: AdvancedSettings
    @State private var rgbRange=0.5
    @State private var selected: PointID?
    @AppStorage("showCurveSplineHandles") private var showSplineHandles=true
    @State private var draggingPoint=false
    @State private var splineDrag:(side:LuminanceEdits.SplineSide,offset:CGPoint)?
    struct PointID: Equatable,Hashable { let row:Int;let channel:Int }
    init(original:LearnedBaseline,advanced:AdvancedSettings,enabled:Binding<Bool>,tab:Binding<Int>,logarithmic:Binding<Bool>,rgbChannel:Binding<Int>,onApply:@escaping(AdvancedSettings)->Void) {
        self.original=original
        self.onApply=onApply;_enabled=enabled;_tab=tab;_logarithmic=logarithmic;_rgbChannel=rgbChannel
        var a=advanced
        a.toneIn=a.activeToneIn ?? original.toneIn
        a.toneOut=a.activeToneOut ?? original.toneOut
        a.coefficients=a.activeCoefficients ?? original.coefficients
        a.toneBezier=nil
        // Ignore stale metadata if a legacy recipe replaced only the samples.
        let samples=LuminanceKnots(inputs:a.toneIn!,outputs:a.toneOut!)
        if let edits=advanced.activeToneEdits,edits.valid,
           edits.rendered==samples || edits.linearSamples==samples {
            a.toneEdits=edits
        } else {a.toneEdits=nil}
        _draft=State(initialValue:a)
        let maxValue=a.coefficients!.flatMap{$0}.map{abs($0)}.max() ?? 0.5
        _rgbRange=State(initialValue:[0.5,1,2,5,10].first{$0>=maxValue} ?? 10)
    }
    var valid:Bool {
        guard let x=draft.toneIn,let y=draft.toneOut,let c=draft.coefficients,
              x.count==y.count,x.count>=2,c.count==13,c.allSatisfy({$0.count==3}) else {return false}
        return zip(x,x.dropFirst()).allSatisfy{$0<$1} && (x+y).allSatisfy{$0.isFinite && (0...1).contains($0)} &&
          c.flatMap{$0}.allSatisfy{$0.isFinite && abs($0)<=10}
    }
    var activeSelection:PointID? {
        guard let id=selected,id.row>=0 else{return nil}
        if tab==0 {
            return id.channel==0 && id.row<handles.inputs.count ? id:nil
        }
        return id.row<13 && (0..<3).contains(id.channel) ? id:nil
    }
    let terms=["Constant","Luminance","Luminance²","Red − L","Green − L","Blue − L","(Red − L) × L","(Green − L) × L","(Blue − L) × L","(Red − L)²","(Green − L)²","(Blue − L)²","(Red − L) × (Blue − L)"]
    let shortTerms=["1","L","L²","R−L","G−L","B−L","RL","GL","BL","R²","G²","B²","RB"]
    var colors:[Color] {["red","green","blue"].map { UITheme.color("curve."+String($0)) }}
    let channels=["Red","Green","Blue"]
    func scaleX(_ x:Double)->Double { LuminanceKnots.scale(x,log:logarithmic) }
    func unscaleX(_ u:Double)->Double { LuminanceKnots.unscale(u,log:logarithmic) }
    private var luminance:LuminanceEdits {
        draft.toneEdits ?? LuminanceEdits(base:LuminanceKnots(inputs:draft.toneIn!,outputs:draft.toneOut!))
    }
    private var handles:LuminanceKnots {luminance.editablePoints}
    func point(_ id:PointID,_ size:CGSize)->CGPoint {
        if tab==0 {
            return CGPoint(x:scaleX(handles.inputs[id.row])*size.width,y:(1-handles.outputs[id.row])*size.height)
        }
        let value=draft.coefficients![id.row][id.channel]
        return CGPoint(x:Double(id.row)/12*size.width,y:(1-(value+rgbRange)/(2*rgbRange))*size.height)
    }
    var ids:[PointID] {
        if tab==0 {
            let anchors=handles.inputs.indices.map{PointID(row:$0,channel:0)}
            return anchors
        }
        return (0..<13).flatMap { row in (0..<3).filter{rgbChannel == -1 || rgbChannel==$0}.map{PointID(row:row,channel:$0)} }
    }
    private func isEndpoint(_ id:PointID)->Bool {
        tab==0 && (id.row==0 || id.row==handles.inputs.count-1)
    }
    private func nearest(_ location:CGPoint,_ size:CGSize)->PointID? {
        var closest:PointID?
        var limit=CGFloat.infinity
        for id in ids {
            let candidate=point(id,size)
            let distance=hypot(candidate.x-location.x,candidate.y-location.y)
            let hitRadius:CGFloat=isEndpoint(id) ? 13:7
            if distance<hitRadius,distance<limit {
                closest=id
                limit=distance
            }
        }
        return closest
    }
    private func graphPosition(_ p:CGPoint,_ size:CGSize)->CGPoint {
        CGPoint(x:scaleX(p.x)*size.width,y:(1-p.y)*size.height)
    }
    private func applyLuminance(_ edits:LuminanceEdits) {
        var next=draft
        let samples=edits.rendered
        next.toneIn=samples.inputs;next.toneOut=samples.outputs
        next.toneEdits=edits
        draft=next
    }
    private func beginPoint(_ location:CGPoint,_ size:CGSize) {
        draggingPoint=false;splineDrag=nil
        let hit=nearest(location,size)
        if tab==0,showSplineHandles,let id=activeSelection {
            let distance: (CGPoint)->CGFloat = { hypot($0.x-location.x,$0.y-location.y) }
            let pointDistance=hit.map{distance(point($0,size))} ?? .infinity
            let controls=luminance.splineHandlePositions(at:id.row)
            if let closest=controls.min(by:{distance(graphPosition($0.position,size))<distance(graphPosition($1.position,size))}) {
                let center=graphPosition(closest.position,size)
                if distance(center)<9,distance(center)<=pointDistance {
                    splineDrag=(closest.side,CGPoint(x:center.x-location.x,y:center.y-location.y))
                    return
                }
            }
        }
        if let hit {
            selected=hit
            draggingPoint=true
            return
        }
        selected=nil
        guard tab==0 else{return}
        var edits=luminance
        edits.materializeEndpoints()
        guard let index=edits.handles.press(location,size:size,log:logarithmic) else{return}
        if edits.handles != handles {applyLuminance(edits)}
        selected=PointID(row:index,channel:0)
        draggingPoint=true
    }
    private func dragPoint(_ id:PointID,_ location:CGPoint,_ size:CGSize) {
        guard size.width>0,size.height>0 else{return}
        let x=BezierCurve.clamp(location.x/size.width),y=BezierCurve.clamp(1-location.y/size.height)
        if tab==0 {
            var edits=luminance
            edits.materializeEndpoints()
            if let splineDrag {
                let input=unscaleX(BezierCurve.clamp((location.x+splineDrag.offset.x)/size.width))
                let output=BezierCurve.clamp(1-(location.y+splineDrag.offset.y)/size.height)
                edits.moveSplineHandle(at:id.row,side:splineDrag.side,to:CGPoint(x:input,y:output))
            } else if draggingPoint {
                edits.move(id.row,input:unscaleX(x),output:y)
            } else {return}
            applyLuminance(edits)
        } else if draggingPoint {
            draft.coefficients![id.row][id.channel]=max(-10,min(10,(2*y-1)*rgbRange))
        }
    }
    private func increment(_ amount:Double) {
        guard let id=activeSelection else{return}
        if tab==0 {
            var edits=luminance
            edits.materializeEndpoints()
            edits.move(id.row,output:handles.outputs[id.row]+amount*0.0025)
            applyLuminance(edits)
        } else {
            draft.coefficients![id.row][id.channel]=max(-10,min(10,draft.coefficients![id.row][id.channel]+amount*rgbRange/250))
        }
    }
    private func resetSelected() {
        guard let id=activeSelection else{return}
        if tab==0 {
            var edits=luminance
            edits.materializeEndpoints()
            let input=edits.handles.inputs[id.row]
            edits.resetSplineHandles(at:input)
            edits.move(id.row,output:edits.base.value(at:input))
            applyLuminance(edits)
        } else {draft.coefficients![id.row][id.channel]=original.coefficients[id.row][id.channel]}
    }
    private func clearSelection() {
        selected=nil
        draggingPoint=false
        splineDrag=nil
    }
    private func deleteSelected() {
        guard let id=activeSelection else{return}
        if tab==0 {
            var edits=luminance
            edits.materializeEndpoints()
            edits.remove(id.row)
            applyLuminance(edits)
        } else {resetSelected()}
        clearSelection()
    }
    private var modelPicker:some View {
        Picker("Model",selection:$tab) {
            Text("Luminance").tag(0);Text("RGB").tag(1)
        }.pickerStyle(.segmented).labelsHidden().pointingCursor().focusEffectDisabled()
    }
    private var header:some View {
        HStack(spacing:6) {
            FlatSwitch(title:"Enable Curves",isOn:$enabled)
                .pointingCursor()
                .help("Enable or bypass the luminance curve and RGB coefficients without losing their values.")
            modelPicker.frame(maxWidth:155)
            Spacer(minLength:2)
            Button("Reset All") {
                clearSelection()
                draft.toneIn=original.toneIn;draft.toneOut=original.toneOut;draft.coefficients=original.coefficients
                draft.toneBezier=nil;draft.toneEdits=nil
            }.controlSize(.small).focusEffectDisabled().pointingCursor().fixedSize()
             .help("Restore the original luminance curve and all RGB coefficients for the active baseline.")
        }.frame(height:ScopePanelLayout.headerHeight)
    }
    private var inputScalePicker:some View {
        Picker("Input scale",selection:$logarithmic){
            Text("Shadow detail").tag(true);Text("Linear").tag(false)
        }.pickerStyle(.segmented).labelsHidden().pointingCursor().frame(width:180).focusEffectDisabled()
    }
    private var outputAxisTitle:some View {
        Text("OUTPUT LUMINANCE").font(.caption2.weight(.semibold)).foregroundStyle(UITheme.color("text.secondary"))
            .lineLimit(1).fixedSize(horizontal:true,vertical:false)
    }
    private var luminanceControls:some View {
        ViewThatFits(in:.horizontal) {
            HStack(spacing:6) {outputAxisTitle;Spacer(minLength:4);inputScalePicker}
            VStack(alignment:.leading,spacing:3) {outputAxisTitle;inputScalePicker}
        }
    }
    private var rgbControls:some View {
        HStack(spacing:8) {
            Picker("Channel",selection:$rgbChannel) {
                Text("All").tag(-1);Text("Red").tag(0);Text("Green").tag(1);Text("Blue").tag(2)
            }.pickerStyle(.segmented).labelsHidden().pointingCursor().frame(minWidth:190,maxWidth:270).focusEffectDisabled()
                .onChange(of:rgbChannel){_,_ in clearSelection()}
            Spacer(minLength:4)
            Picker("Range",selection:$rgbRange){
                ForEach([0.1,0.25,0.5,1,2,5,10],id:\.self){r in Text("±\(r.formatted())").tag(r)}
            }.frame(width:110).focusEffectDisabled().pointingCursor()
        }
    }
    private var axisWidth:CGFloat {tab==0 ? 34:45}
    private var axisInset:CGFloat {tab==0 ? 10:7}
    private var verticalAxis:some View {
        GeometryReader {geo in
            ForEach(0..<5,id:\.self){i in
                let label=tab==0 ? String(format:"%.2f",1-Double(i)/4):String(format:"%+.2f",rgbRange*(1-Double(i)/2))
                Text(label).font(.caption2.monospacedDigit()).foregroundStyle(UITheme.color("text.secondary"))
                    .lineLimit(1).frame(width:geo.size.width,alignment:.trailing)
                    .position(x:geo.size.width/2,y:axisInset+max(0,geo.size.height-2*axisInset)*Double(i)/4)
            }
        }.frame(width:axisWidth)
    }
    private var horizontalAxis:some View {
        GeometryReader {geo in
            let ticks=CurvePanelLayout.horizontalTicks(luminance:tab==0,width:geo.size.width)
            HStack(spacing:0) {
                ForEach(ticks,id:\.self){i in
                    Text(tab==0 ? unscaleX(Double(i)/4).formatted(.number.precision(.fractionLength(0...4))):shortTerms[i])
                        .font(.caption2.monospaced()).foregroundStyle(UITheme.color("text.secondary")).lineLimit(1)
                        .minimumScaleFactor(0.75)
                    if i != ticks.last {Spacer(minLength:2)}
                }
            }.frame(maxWidth:.infinity)
        }.frame(height:15)
    }
    private var graphWithAxes:some View {
        VStack(spacing:1) {
            HStack(alignment:.top,spacing:6) {
                verticalAxis
                chart.frame(minHeight:135)
            }.layoutPriority(1)
            HStack(spacing:6) {
                Color.clear.frame(width:axisWidth,height:1)
                horizontalAxis.padding(.horizontal,axisInset)
            }
            Text(tab==0 ? "INPUT LUMINANCE":"REGRESSION FEATURE · R solid / G dashed / B dotted")
                .font(.caption2.weight(.semibold)).foregroundStyle(UITheme.color("text.secondary"))
                .lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth:.infinity)
        }.frame(maxHeight:.infinity)
    }
    private var readout:String {
        guard let id=activeSelection else{return tab==0 ? "Click a dot to select it or the graph to add one.":"Click a point to select it."}
        if tab==0 {
            let input=handles.inputs[id.row].formatted(.number.precision(.fractionLength(0...7)))
            let output=handles.outputs[id.row].formatted(.number.precision(.fractionLength(0...7)))
            return "Point \(id.row+1) · In \(input) → Out \(output)"
        }
        let value=draft.coefficients![id.row][id.channel].formatted(.number.precision(.fractionLength(0...9)))
        return "\(channels[id.channel]) · \(terms[id.row]) · \(value)"
    }
    private var pointReadout:some View {
        HStack(spacing:6) {
            Text(readout).font(activeSelection==nil ? .caption:.system(.caption,design:.monospaced))
                .foregroundStyle(activeSelection==nil ? UITheme.color("text.secondary"):UITheme.color("text.primary"))
                .lineLimit(1).minimumScaleFactor(0.75).help(readout)
            Spacer(minLength:2)
            if activeSelection != nil {Button("Reset point"){resetSelected()}.focusEffectDisabled().pointingCursor()}
        }.padding(6).background(UITheme.color("window.card"),in:RoundedRectangle(cornerRadius:6))
    }
    private var editingHint:some View {
        HStack(spacing:6) {
            if tab==0 {
                HStack(spacing:4) {
                    FlatSwitch(title:"Spline handles",isOn:$showSplineHandles).pointingCursor()
                    Text("Spline handles")
                }.help("Drag a spline handle horizontally or vertically to reshape the curve.")
            }
            Spacer(minLength:2)
            Text(tab==0 ? "Delete removes · ↑↓ adjusts":"Delete resets · ↑↓ adjusts")
                .lineLimit(1).minimumScaleFactor(0.65)
        }.font(.caption2).foregroundStyle(UITheme.color("text.secondary"))
    }
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            header
            if tab==0 {luminanceControls}
            else {rgbControls}
            graphWithAxes
            pointReadout
            editingHint
        }.padding(10).frame(maxWidth:.infinity,maxHeight:.infinity)
         .onChange(of:tab){_,_ in clearSelection()}
         .onChange(of:draft){_,v in if valid {onApply(v)}}

    }
    private func tonePath(_ inputs:[Double],_ outputs:[Double],_ size:CGSize)->Path {
        var line=Path()
        for i in inputs.indices {
            let x=scaleX(inputs[i])*size.width
            let p=CGPoint(x:x,y:(1-outputs[i])*size.height)
            if i==0 {line.move(to:p);continue}
            // A straight segment in the renderer bends on the shadow axis.
            if logarithmic && size.width>0 {
                let start=scaleX(inputs[i-1])*size.width
                for u in stride(from:start+1,to:x,by:1) {
                    let t=(unscaleX(u/size.width)-inputs[i-1])/(inputs[i]-inputs[i-1])
                    let y=outputs[i-1]+t*(outputs[i]-outputs[i-1])
                    line.addLine(to:CGPoint(x:u,y:(1-y)*size.height))
                }
            }
            line.addLine(to:p)
        }
        return line
    }
    var chart:some View {
        GeometryReader { geo in
            let size=CGSize(width:max(0,geo.size.width-2*axisInset),height:max(0,geo.size.height-2*axisInset))
            let inside: (CGPoint)->CGPoint = { CGPoint(x:$0.x-axisInset,y:$0.y-axisInset) }
            ZStack {
                RoundedRectangle(cornerRadius:6).fill(UITheme.color("graph.background"))
                let gridColor=UITheme.color("curve.grid")
                let luminanceColor=UITheme.color("curve.luminance")
                let channelColors=colors
                let markerColor=UITheme.color("overlay.ink")
                Canvas { ctx,sz in
                    for i in 0...4 {
                        let x=sz.width*Double(i)/4,y=sz.height*Double(i)/4
                        var grid=Path()
                        grid.move(to:CGPoint(x:x,y:0));grid.addLine(to:CGPoint(x:x,y:sz.height))
                        grid.move(to:CGPoint(x:0,y:y));grid.addLine(to:CGPoint(x:sz.width,y:y))
                        ctx.stroke(grid,with:.color(gridColor.opacity(0.2)),lineWidth:1)
                    }
                    let groups=tab==0 ? [0] : (rgbChannel == -1 ? [0,1,2] : [rgbChannel])
                    if tab==0 {
                        let reference=tonePath(original.toneIn,original.toneOut,sz)
                        ctx.stroke(reference,with:.color(gridColor.opacity(0.7)),style:StrokeStyle(lineWidth:1.2,dash:[4,4]))
                    }
                    for ch in groups {
                        let points=ids.filter{$0.channel==ch}
                        let color=tab==0 ? luminanceColor : channelColors[ch]
                        var line=Path()
                        if tab==0 {
                            // Draw all samples, but mark only explicit handles.
                            line=tonePath(draft.toneIn!,draft.toneOut!,sz)
                        } else {
                            for (i,id) in points.enumerated() {
                                let p=point(id,sz)
                                if i==0{line.move(to:p)}else{line.addLine(to:p)}
                            }
                        }
                        ctx.stroke(line,with:.color(color.opacity(0.85)),style:StrokeStyle(lineWidth:1.8,dash:tab==0 || ch==0 ? []:ch==1 ? [6,3]:[2,3]))
                        if tab==0,showSplineHandles,let id=activeSelection {
                            let anchor=point(id,sz)
                            for control in luminance.splineHandlePositions(at:id.row) {
                                let p=graphPosition(control.position,sz)
                                var arm=Path()
                                arm.move(to:anchor);arm.addLine(to:p)
                                ctx.stroke(arm,with:.color(markerColor.opacity(0.6)),lineWidth:1)
                                let marker=Path(ellipseIn:CGRect(x:p.x-4,y:p.y-4,width:8,height:8))
                                ctx.stroke(marker,with:.color(markerColor),lineWidth:1.5)
                            }
                        }
                        for id in points {
                            let p=point(id,sz)
                            let radius:CGFloat=isEndpoint(id) ? (selected==id ? 8:6):(selected==id ? 6:3.2)
                            let marker=Path(ellipseIn:CGRect(x:p.x-radius,y:p.y-radius,width:2*radius,height:2*radius))
                            ctx.fill(marker,with:.color(color))
                            if selected==id {ctx.stroke(marker,with:.color(markerColor),lineWidth:1.8)}
                        }
                    }
                }.padding(axisInset)
                .accessibilityLabel(tab==0 ? "Interactive luminance curve graph" : "Interactive RGB coefficient graph")
                GraphInteraction(hasPointSelection:activeSelection != nil,
                                 begin:{location in beginPoint(inside(location),size)},
                                 drag:{location in if let id=activeSelection {dragPoint(id,inside(location),size)}},
                                 end:{draggingPoint=false;splineDrag=nil},arrow:increment,
                                 deleteSelection:deleteSelected,clearSelection:clearSelection)
                .accessibilityLabel("Interactive graph mouse tracking")
            }
            .contentShape(Rectangle())
        }
    }
}

struct StorageSaverStudioCommands:Commands {
    @FocusedObject private var model:Model?
    @ObservedObject var clipboardModel:Model
    var body:some Commands {
        CommandGroup(replacing:.appSettings) {
            Button("Settings…") {UITheme.shared.openInEditor()}
                .keyboardShortcut(",",modifiers:.command)
        }
        CommandGroup(after:.appInfo) {
            if ApplicationsShortcut.current != nil {
                Button("Add to Applications") {
                    Task { await ApplicationsShortcut.add(automatic: false) }
                }
            }
            Button("Restart Storage Saver Studio") {clipboardModel.restartApplication()}
                .keyboardShortcut("r",modifiers:[.command,.shift])
                .disabled(clipboardModel.exporting || clipboardModel.cropEditing || clipboardModel.showingCameraImport)
        }
        CommandGroup(replacing:.saveItem) {
            let scopes=model?.batchExportScopes ?? []
            Button("Save") {model?.export()}
                .keyboardShortcut("s",modifiers:.command)
                .disabled(model?.ready != true || model?.exporting == true || model?.cropEditing == true)
            Button("Save As…") {model?.export(chooseDestination:true)}
                .keyboardShortcut("s",modifiers:[.command,.shift])
                .disabled(model?.ready != true || model?.exporting == true || model?.cropEditing == true)
            Button("Save All") {model?.export(scope:.all)}
                .disabled(!scopes.contains(.all))
            Button("Save all except rejected (X)") {model?.export(scope:.excludingRejected)}
                .disabled(!scopes.contains(.excludingRejected))
            Button("Save All (P)icked ♥") {model?.export(scope:.picked)}
                .disabled(!scopes.contains(.picked))
            Button("Set Save Path…") {model?.setSavePath()}
                .disabled(model == nil || model?.exporting == true)
            Button("Save Folder Defaults…") {model?.saveFolderDefaults()}
                .disabled(model?.ready != true || model?.busy == true || model?.exporting == true || model?.cropEditing == true)
        }
        CommandMenu("Diagnostics") {
            Button("Static Carousel Test…") {clipboardModel.openStaticCarousel()}
                .keyboardShortcut("t",modifiers:[.command,.option,.shift])
                .disabled(!clipboardModel.canOpenStaticCarousel)
        }
        CommandMenu("Zoom") {
            Button(model?.imageFullscreen==true ? "Exit Image Full Screen":"Show Image Full Screen") {model?.toggleImageFullscreen()}
                .keyboardShortcut("x",modifiers:.command)
                .disabled(model?.photo==nil)
            Divider()
            Button("Zoom In") {model?.stepZoom(inward:true)}
                .keyboardShortcut("+",modifiers:.command)
                .disabled(model?.canStepZoom != true)
            Button("Zoom Out") {model?.stepZoom(inward:false)}
                .keyboardShortcut("-",modifiers:.command)
                .disabled(model?.canStepZoom != true)
            Divider()
            Button("Fit to Window") {model?.previewZoom.select(.fit)}
                .keyboardShortcut("1",modifiers:.command)
                .disabled(model?.photo==nil)
            Button("Actual Size (1×)") {model?.previewZoom.select(.actual)}
                .keyboardShortcut("0",modifiers:.command)
                .disabled(model?.photo==nil)
            ForEach(2...8,id:\.self) {factor in
                Button("Zoom to \(factor)×") {model?.previewZoom.select(.multiple(factor))}
                    .keyboardShortcut(KeyEquivalent(Character(String(factor))),modifiers:.command)
                    .disabled(model?.photo==nil)
            }
        }
        CommandGroup(after:.textEditing) {
            Button("Previous Photo") {model?.switchPhoto(-1)}
                .keyboardShortcut(.leftArrow,modifiers:[.command,.option])
                .disabled(model?.filmstrip.entries.isEmpty != false)
            Button("Next Photo") {model?.switchPhoto(1)}
                .keyboardShortcut(.rightArrow,modifiers:[.command,.option])
                .disabled(model?.filmstrip.entries.isEmpty != false)
            Button("Duplicate Selected Photos") {model?.duplicateSelectedPhotos()}
                .keyboardShortcut("d",modifiers:.command)
                .disabled(model?.canDuplicatePhotos != true)
            Button("Remove Selected Photos from Carousel") {model?.removeSelectedPhotos()}
                .disabled(model?.filmstrip.selectedIDs.isEmpty != false)
            Button("Select All Photos") {model?.selectAllPhotos()}
                .disabled(model?.filmstrip.entries.isEmpty != false)
            Button("Mark Picked (P or Z)") {model?.setDisposition(.picked)}
                .disabled(model?.filmstrip.selectedIDs.isEmpty != false)
            Button("Mark Rejected (X)") {model?.setDisposition(.rejected)}
                .disabled(model?.filmstrip.selectedIDs.isEmpty != false)
            Button("Unmark (U)") {model?.setDisposition(.unmarked)}
                .disabled(model?.filmstrip.selectedIDs.isEmpty != false)
            Button("Copy Photo Settings") {clipboardModel.copyPhotoSettings()}
                .disabled(clipboardModel.filmstrip.selectedIDs.isEmpty)
            Button("Paste Photo Settings") {clipboardModel.pastePhotoSettings()}
                .disabled(clipboardModel.filmstrip.selectedIDs.isEmpty)
            Button("Paste Changed Photo Settings (⇧⌘V)") {clipboardModel.pastePhotoSettings(mergeOnly:true)}
                .disabled(clipboardModel.filmstrip.selectedIDs.isEmpty)
        }
        CommandGroup(after:.importExport) {
            Button("Add Folder…") {model?.chooseFolders()}
                .keyboardShortcut("o",modifiers:[.command,.shift])
                .disabled(model==nil || model?.cropEditing==true || model?.imageFullscreen==true)

            Button("Import from Camera…") {model?.openManualImport()}
                .keyboardShortcut("i",modifiers:.command)
                .disabled(model==nil || model?.showingCameraImport==true || model?.cropEditing==true || model?.imageFullscreen==true)
            Button("Load Settings…") {model?.openSettings()}
                .disabled(model==nil || model?.busy==true || model?.exporting==true)
        }
    }
}
private final class BrowserReviewDelegate:NSObject,NSApplicationDelegate {
    private var pending:[URL]=[]
    private var handler:((URL)->Void)?
    func attach(_ action:@escaping (URL)->Void) {
        handler=action
        let queued=pending;pending.removeAll()
        queued.forEach(action)
    }
    private func register() {
        NSAppleEventManager.shared().setEventHandler(self,andSelector:#selector(receiveURL(_:reply:)),forEventClass:0x4755524c,andEventID:0x4755524c)
    }
    func applicationWillFinishLaunching(_ notification:Notification) {register()}
    func applicationDidFinishLaunching(_ notification:Notification) {register()}
    func application(_ application:NSApplication,open urls:[URL]) {
        for url in urls where url.scheme=="sss" {deliver(url)}
    }
    private func deliver(_ url:URL) {
        DispatchQueue.main.async {
            if let handler=self.handler {handler(url)}
            else if self.pending.count<8 {self.pending.append(url)}
        }
    }
    @objc private func receiveURL(_ event:NSAppleEventDescriptor,reply:NSAppleEventDescriptor) {
        guard let text=event.paramDescriptor(forKeyword:0x2d2d2d2d)?.stringValue,let url=URL(string:text) else{return}
        deliver(url)
    }
}
@main struct StorageSaverStudioApp: App {
    @NSApplicationDelegateAdaptor(BrowserReviewDelegate.self) private var browserDelegate
    @StateObject private var model=Model()
    var body: some Scene {
        WindowGroup("Storage Saver Studio") {
            ContentView(m:model).task { await ApplicationsShortcut.add(automatic: true) }.onAppear {
                browserDelegate.attach { [weak model] url in
                    model?.start();model?.openBrowserReview(url)
                }
            }
        }.defaultSize(width:1280,height:780).restorationBehavior(.disabled)
            .handlesExternalEvents(matching:["*"])
            .windowStyle(.hiddenTitleBar)
            .commands {StorageSaverStudioCommands(clipboardModel:model)}
    }
}
