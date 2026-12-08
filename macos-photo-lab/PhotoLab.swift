import SwiftUI
import AppKit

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
        return String(cleaned.prefix(70))+"-"+String(id.uuidString.prefix(8))
    }
}

final class Worker {
    let process = Process(), input = Pipe(), output = Pipe()
    private var pending = Data()
    init(quality:QualityOfService = .userInitiated) throws {
        guard let url = Bundle.main.url(forResource: "repo-path", withExtension: "txt") else {
            throw NSError(domain: "PhotoLab", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing repository path. Rebuild the app."])
        }
        let root = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        process.executableURL = URL(fileURLWithPath: root).appendingPathComponent(".venv/bin/python")
        process.arguments = ["-u", root + "/macos-photo-lab/worker.py"]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        environment["SS_PHOTO_LAB_WORKER_ROLE"]=quality == .utility ? "background":"preview"
        if quality == .utility {
            environment["OMP_NUM_THREADS"]="1"
            environment["OPENBLAS_NUM_THREADS"]="1"
            environment["VECLIB_MAXIMUM_THREADS"]="1"
        }
        process.environment = environment
        process.qualityOfService=quality
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.standardError
        try process.run()
    }
    deinit { if process.isRunning { process.terminate() } }
    func request(_ q: [String: Any]) throws -> [String: Any] {
        guard process.isRunning else { throw NSError(domain: "PhotoLab", code: 2, userInfo: [NSLocalizedDescriptionKey: "RAW worker exited. Reopen Photo Lab."]) }
        var data = try JSONSerialization.data(withJSONObject: q); data.append(10)
        try input.fileHandleForWriting.write(contentsOf: data)
        while pending.firstIndex(of: 10) == nil {
            let chunk = output.fileHandleForReading.availableData
            if chunk.isEmpty { throw NSError(domain:"PhotoLab", code: 3, userInfo:[NSLocalizedDescriptionKey:"RAW worker stopped unexpectedly."]) }
            pending.append(chunk)
        }
        let end = pending.firstIndex(of: 10)!
        let line = pending.prefix(upTo: end)
        pending.removeSubrange(...end)
        let result = try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] ?? [:]
        if result["ok"] as? Bool != true {
            throw NSError(domain:"PhotoLab", code:4, userInfo:[NSLocalizedDescriptionKey:result["error"] as? String ?? "Invalid worker response"])
        }
        return result
    }
}

final class Model: ObservableObject {
    struct EditState:Equatable {
        var controls:Controls
        var advanced:AdvancedSettings
        var profile:UUID?
        var editTouched:Bool
        var curvesTouched:Bool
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
        if canUndo != history.canUndo {canUndo=history.canUndo}
        if canRedo != history.canRedo {canRedo=history.canRedo}
    }
    private func markTouched(_ before:EditState) {
        guard historyEnabled && !applyingHistory else{return}
        if !editTouched && (!controls.editMatches(before.controls) || !advanced.editMatches(before.advanced)) {editTouched=true}
        if !curvesTouched && !advanced.curvesMatch(before.advanced) {curvesTouched=true}
    }
    func historyBoundary() {history.boundary()}
    private func recordEdit(_ before:EditState) {
        guard historyEnabled && !applyingHistory else{return}
        history.record(before,after:editState,at:ProcessInfo.processInfo.systemUptime,tracking:NSEvent.pressedMouseButtons & 1 != 0)
        publishHistoryAvailability()
    }
    private func atomicEdit(_ action:()->Void) {
        let before=editState
        historyBoundary();applyingHistory=true
        action()
        applyingHistory=false;recordEdit(before);historyBoundary();persistSettings()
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
        if let state=history.undo(current:editState) {restoreEdit(state)}
    }
    func redo() {
        if let state=history.redo(current:editState) {restoreEdit(state)}
    }
    func installHistoryMonitor() {
        guard historyMonitor==nil else{return}
        historyMonitor=NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.leftMouseDown,.scrollWheel]) { [weak self] event in
            guard let self=self,NSApp.modalWindow==nil,NSApp.keyWindow?.attachedSheet==nil,NSApp.keyWindow?.sheetParent==nil else{return event}
            if event.type == .leftMouseDown || (event.type == .scrollWheel && event.phase == .began) {self.historyBoundary();return event}
            if event.type == .keyDown {
                let modifiers=event.modifierFlags.intersection([.command,.shift,.option,.control])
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
    @Published var activeSavedProfile:UUID?
    @Published var savingProfile=false
    @Published var profileMessage=""
    var profileFolder:URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/SS Photo Lab/Saved Settings",isDirectory:true)
    }
    var activeProfileName:String {
        guard let p=savedProfiles.first(where:{$0.id==activeSavedProfile}) else {return "Custom settings"}
        var a=advanced;a.syncFavorites(hdrStrength:controls.hdr)
        var saved=p.advanced;saved.syncFavorites(hdrStrength:p.controls.hdr)
        return p.controls==controls && saved==a ? p.name:p.name+" · modified"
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
                    profiles.append(item)
                }
            }
            profiles.sort{$0.created<$1.created}
            savedProfiles=profiles
            activeSavedProfile=UserDefaults.standard.string(forKey:"savedProfileID").flatMap(UUID.init(uuidString:))
            ensureBuiltIns([.learned,.neutral])
        } catch { self.error="Cannot open saved settings: "+error.localizedDescription }
    }
    private func ensureBuiltIns(_ items:[SavedSettings]) {
        guard let candidate=items.first else{return}
        let remaining=Array(items.dropFirst())
        let next={ [weak self] in self?.ensureBuiltIns(remaining) }
        let fm=FileManager.default
        if let existing=savedProfiles.first(where:{$0.id==candidate.id}) {
            let folder=profileFolder.appendingPathComponent(existing.folderName)
            if !fm.fileExists(atPath:folder.appendingPathComponent("PIPELINE_PRESET.json").path) {
                compileProfile(existing,folder:folder,select:false,insert:false,completion:{next()})
            } else {next()}
        } else {
            saveProfile(candidate,select:false,completion:{next()})
        }
    }
    func loadProfile(_ profile:SavedSettings) {
        var a=profile.advanced;a.migrateCurves();a.syncFavorites(hdrStrength:profile.controls.hdr)
        atomicEdit {
            controls=profile.controls;advanced=a
            activeSavedProfile=profile.id
            editTouched=false;curvesTouched=false
            UserDefaults.standard.set(profile.id.uuidString,forKey:"savedProfileID")
        }
        profileMessage="Loaded "+profile.name
    }
    func saveCurrent(_ name:String) {
        let title=name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !title.isEmpty else{return}
        var a=advanced;a.migrateCurves();a.syncFavorites(hdrStrength:controls.hdr)
        saveProfile(SavedSettings(id:UUID(),name:title,created:Date(),controls:controls,advanced:a),select:true)
    }
    func saveProfile(_ item:SavedSettings,select:Bool,completion:(()->Void)?=nil) {
        guard !savingProfile else{return}
        do {
            let dir=profileFolder.appendingPathComponent(item.folderName,isDirectory:true)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
            compileProfile(item,folder:dir,select:select,insert:true,completion:completion)
        } catch {self.error="Cannot save profile: "+error.localizedDescription}
    }
    func compileProfile(_ item:SavedSettings,folder:URL,select:Bool,insert:Bool,completion:(()->Void)?=nil) {
        savingProfile=true
        profileQueue.async {
            do {
                let worker=try Worker(quality:.utility)
                _=try worker.request(["op":"save_profile","settings":item.controls.dictionary,
                    "advanced":item.advanced.dictionary,"destination":folder.appendingPathComponent("PIPELINE_PRESET.json").path,"name":item.name])
                if insert {
                    let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
                    try encoder.encode(item).write(to:folder.appendingPathComponent("settings.json"),options:[.atomic])
                }
                DispatchQueue.main.async {
                    if insert {self.savedProfiles.append(item);self.savedProfiles.sort{$0.created<$1.created}}
                    if select {
                        self.activeSavedProfile=item.id;UserDefaults.standard.set(item.id.uuidString,forKey:"savedProfileID")
                        if self.controls.editMatches(item.controls) && self.advanced.editMatches(item.advanced) {self.editTouched=false}
                        if self.advanced.curvesMatch(item.advanced) {self.curvesTouched=false}
                        self.persistSettings()
                    }
                    self.savingProfile=false;self.profileMessage="Saved "+item.name
                    completion?()
                }
            } catch {DispatchQueue.main.async {self.savingProfile=false;self.error="Cannot save settings: "+error.localizedDescription}}
        }
    }
    func showProfileFolder() {
        NSWorkspace.shared.open(profileFolder)
    }
    private let settingsWriter=SettingsWriter()
    func flushSettings(){settingsWriter.flush()}
    private func persistSettings() {
        guard historyEnabled else{return}
        settingsWriter.submit(.init(controls:controls,advanced:advanced,editTouched:editTouched,curvesTouched:curvesTouched))
    }
    @Published var controls = Controls() {
        didSet {
            guard oldValue != controls else{return}
            let before=EditState(controls:oldValue,advanced:advanced,profile:activeSavedProfile,editTouched:editTouched,curvesTouched:curvesTouched)
            markTouched(before);recordEdit(before)
            if !applyingHistory {persistSettings()}
            schedule()
        }
    }
    @Published var advanced = AdvancedSettings.defaults {
        didSet {
            guard oldValue != advanced else{return}
            let before=EditState(controls:controls,advanced:oldValue,profile:activeSavedProfile,editTouched:editTouched,curvesTouched:curvesTouched)
            markTouched(before);recordEdit(before)
            if !applyingHistory {persistSettings()}
            schedule()
        }
    }
    @Published var photo: NSImage?
    struct Reference { let image: NSImage; let name: String }
    @Published var references: [Reference?] = [nil, nil]
    private var referenceRequests=[UUID(),UUID()]
    @Published var referenceSlot = 0 {
        didSet { UserDefaults.standard.set(referenceSlot, forKey: "referenceSlot") }
    }
    var reference: NSImage? { references[referenceSlot]?.image }
    var referenceName: String { references[referenceSlot]?.name ?? "Choose Reference \(referenceSlot == 0 ? "A" : "B")" }
    var hasReference: Bool { references.contains { $0 != nil } }
    enum ViewMode: String, CaseIterable { case split, single }
    @Published var viewMode: ViewMode = .single {
        didSet {
            UserDefaults.standard.set(viewMode.rawValue,forKey:"viewMode")
            if viewMode != .single { singleShowsReference=false }
        }
    }
    @Published var singleShowsReference = false
    private var spaceMonitor: Any?
    private var focusObservers: [NSObjectProtocol] = []
    func installSpaceMonitor() {
        guard spaceMonitor == nil else { return }
        spaceMonitor = NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.keyUp]) { [weak self] event in
            guard let self=self, event.keyCode == 49 else { return event }
            if event.type == .keyUp {
                if self.singleShowsReference {
                    self.singleShowsReference=false
                    return nil
                }
                return event
            }
            guard self.viewMode == .single, self.reference != nil, NSApp.modalWindow == nil,
                  event.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty else { return event }
            if !event.isARepeat { self.singleShowsReference=true }
            return nil
        }
        for name in [NSApplication.didResignActiveNotification, NSWindow.didResignKeyNotification] {
            focusObservers.append(NotificationCenter.default.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in
                self?.singleShowsReference=false
            })
        }
    }
    func removeSpaceMonitor() {
        if let monitor=spaceMonitor { NSEvent.removeMonitor(monitor);spaceMonitor=nil }
        for observer in focusObservers { NotificationCenter.default.removeObserver(observer) }
        focusObservers.removeAll()
        singleShowsReference=false
    }
    @Published var name = "No RAW selected"
    @Published var status = "Open a CR3 to start"
    @Published var busy = false
    @Published var ready = false
    @Published var exporting = false
    @Published var error: String?
    @Published var lastOutput: URL?
    @Published var lastJPEG: URL?
    @Published var hdrDisplay = true
    @Published var rawWidth=0
    @Published var rawHeight=0
    var resolutionChoice:Int {advanced.customWidth != nil && advanced.customHeight != nil ? -1:advanced.longEdge}
    var requestedDimensions:(Int,Int) {
        if let w=advanced.customWidth,let h=advanced.customHeight {return (w,h)}
        let w=rawWidth>0 ? rawWidth:5760,h=rawHeight>0 ? rawHeight:3840
        let scale=min(1,Double(advanced.longEdge)/Double(max(w,h)))
        return (max(2,2*Int((Double(w)*scale/2).rounded())),max(2,2*Int((Double(h)*scale/2).rounded())))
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
    // True only while the current preview is actually being processed, never while debouncing.
    @Published var sizesPending=false
    private(set) var previewCompletionWasSuccessful=false
    @Published var targetDimensions=""
    @Published var previewMS:Int?=nil
    @Published var previewEncodeMS:Int?=nil
    private struct RenderKey:Equatable {
        let controls:Controls
        let advanced:AdvancedSettings
    }
    private struct ExportTiming {
        let key:RenderKey
        let ms:Int
    }
    @Published private var exportTimings:[ExportTiming]=[]
    private var timingKey:RenderKey {RenderKey(controls:controls,advanced:advanced.renderIdentity)}
    var exportMS:Int? {
        guard !exportTimings.isEmpty else{return nil}
        let key=timingKey
        return exportTimings.last(where:{$0.key==key})?.ms
    }
    func acceptSizes(_ response:[String:Any],exact:Bool) {
        if let n=response["original_bytes"] as? NSNumber {originalBytes=n.int64Value}
        if exact || !sizesExact {
            if let d=response["sizes"] as? [String:NSNumber] {outputSizes=d.mapValues{$0.int64Value}}
            if let w=response["target_width"],let h=response["target_height"] {targetDimensions="\(w) × \(h)"}
        }
        if exact {sizesExact=true} else {sizesPending=false}
        if let s=response["preview_format"] as? String {previewFormat=s}
        if !exact {previewMS=(response["ms"] as? NSNumber)?.intValue;previewEncodeMS=(response["encode_ms"] as? NSNumber)?.intValue}
    }
    private let previewQueue=DispatchQueue(label:"PhotoLab.preview",qos:.userInitiated)
    private let exportQueue=DispatchQueue(label:"PhotoLab.export",qos:.utility)
    private let profileQueue=DispatchQueue(label:"PhotoLab.profiles",qos:.utility)
    private var previewWorker:Worker?
    private var sourceURL:URL?
    private let renderDebouncer=PreviewDebouncer()
    private var generation = 0
    private var rendering = false
    private var needsRender = false
    private var loaded = false
    private var first = true
    func start() {
        guard first else { return }; first = false
        let args = ProcessInfo.processInfo.arguments
        let defaults = UserDefaults.standard
        for slot in 0...1 {
            if let path = defaults.string(forKey:"referencePath\(slot)") {
                setReference(URL(fileURLWithPath:path),slot:slot,select:false,quiet:true)
            }
        }
        referenceSlot = min(1,max(0,defaults.integer(forKey:"referenceSlot")))
        if let encoded=defaults.data(forKey:"controls"),let saved=try? JSONDecoder().decode(Controls.self,from:encoded) { controls=saved }
        if args.count > 4, let data=args[4].data(using:.utf8),let saved=try? JSONDecoder().decode(Controls.self,from:data) { controls=saved }
        if let data=defaults.data(forKey:"advanced"),var saved=try? JSONDecoder().decode(AdvancedSettings.self,from:data) { saved.migrateCurves();saved.syncFavorites(hdrStrength:controls.hdr);advanced=saved }
        loadLibrary()
        viewMode = ViewMode(rawValue:defaults.string(forKey:"viewMode") ?? "") ?? .single
        if args.count > 1, FileManager.default.fileExists(atPath: args[1]) {
            load(URL(fileURLWithPath: args[1]))
        } else if let path=defaults.string(forKey:"lastRaw"),FileManager.default.fileExists(atPath:path) {
            load(URL(fileURLWithPath:path))
        }
        for slot in 0...1 where args.count > slot+2 {
            let path=args[slot+2]
            setReference(URL(fileURLWithPath:path),slot:slot,select:false,quiet:true)
        }
        if args.count > 2 && defaults.object(forKey:"referenceSlot") == nil { referenceSlot=0 }
        let current=savedProfiles.first(where:{$0.id==activeSavedProfile}) ?? (activeSavedProfile==SavedSettings.learnedID ? .learned:.neutral)
        editTouched=defaults.object(forKey:"editTouched") as? Bool ?? (!controls.editMatches(current.controls) || !advanced.editMatches(current.advanced))
        curvesTouched=defaults.object(forKey:"curvesTouched") as? Bool ?? !advanced.curvesMatch(current.advanced)
        historyEnabled=true
        persistSettings()
    }
    func openRaw() {
        let panel = NSOpenPanel(); panel.title = "Choose a camera RAW photograph"
        panel.allowsMultipleSelection = false; panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url { load(url) }
    }
    func openReference(slot: Int) {
        let panel = NSOpenPanel(); panel.title = "Choose Reference \(slot == 0 ? "A" : "B")"
        panel.allowsMultipleSelection = false; panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url { setReference(url,slot:slot) }
    }
    func setReference(_ url:URL,slot:Int,select:Bool=true,quiet:Bool=false) {
        guard (0...1).contains(slot) else{return}
        let request=UUID();referenceRequests[slot]=request
        DispatchQueue.global(qos:.userInitiated).async {
            let image=(try? Data(contentsOf:url)).flatMap{NSImage(data:$0)}
            DispatchQueue.main.async {
                guard self.referenceRequests[slot]==request else{return}
                if let image=image {
                    self.references[slot]=Reference(image:image,name:url.lastPathComponent)
                    UserDefaults.standard.set(url.path,forKey:"referencePath\(slot)")
                    if select {self.referenceSlot=slot}
                } else if !quiet {self.error="Cannot read reference image."}
            }
        }
    }
    func load(_ url: URL) {
        guard !busy && !exporting else { return }
        renderDebouncer.cancel(); needsRender=false; generation += 1; loaded = false; ready = false
        previewCompletionWasSuccessful=false
        busy = true; status = "Developing RAW…"; name = url.lastPathComponent; photo = nil
        outputSizes=[:];originalBytes=0;targetDimensions="";sizesPending=true;sizesExact=false
        previewMS=nil;previewEncodeMS=nil;exportTimings=[]
        let snapshot=advanced
        previewQueue.async {
            do {
                if self.previewWorker == nil {self.previewWorker=try Worker()}
                let response=try self.previewWorker!.request(["op":"load","path":url.path,"advanced":snapshot.dictionary])
                DispatchQueue.main.async {
                    self.loaded = true; self.ready = true; self.busy = false
                    self.sourceURL=url
                    UserDefaults.standard.set(url.path,forKey:"lastRaw")
                    if let n=response["original_bytes"] as? NSNumber {self.originalBytes=n.int64Value}
                    self.rawWidth=(response["width"] as? NSNumber)?.intValue ?? 0
                    self.rawHeight=(response["height"] as? NSNumber)?.intValue ?? 0
                    self.status = "RAW \(response["width"] ?? "?") × \(response["height"] ?? "?")"
                    self.schedule(delay:0)
                }
            } catch { DispatchQueue.main.async { self.busy=false; self.error=error.localizedDescription; self.status="RAW load failed";self.sizesPending=false } }
        }
    }
    func resetAll() {
        atomicEdit {
            controls=Controls()
            advanced=AdvancedSettings.defaults
            activeSavedProfile=SavedSettings.defaultID
            editTouched=false;curvesTouched=false
            UserDefaults.standard.set(SavedSettings.defaultID.uuidString,forKey:"savedProfileID")
        }
        profileMessage="Reset to defaults"
    }
    func schedule(delay:TimeInterval=PreviewDebouncer.idleDelay) {
        guard loaded else{return}
        generation+=1;needsRender=false;if sizesExact {sizesExact=false}
        previewCompletionWasSuccessful=false
        if delay>0 {
            // Supersede any older in-flight preview without signaling completion.
            // Its worker may finish, but no new render/indicator starts until idle.
            if sizesPending {sizesPending=false}
            if status != "Waiting for adjustments to settle…" {status="Waiting for adjustments to settle…"}
        }
        renderDebouncer.schedule(delay:delay) {[weak self] in
            guard let self=self else{return}
            self.needsRender=true;self.render()
        }
    }
    func render() {
        guard loaded && !rendering && needsRender else { return }
        needsRender=false; rendering=true
        previewCompletionWasSuccessful=false;sizesPending=true
        status="Rendering preview…"
        let id=generation, settings=controls, advancedSettings=advanced
        previewQueue.async {
            do {
                let r=try self.previewWorker!.request(["op":"preview","settings":settings.dictionary,"advanced":advancedSettings.dictionary])
                guard let s=r["image"] as? String, let data=Data(base64Encoded:s), let image=NSImage(data:data) else {
                    throw NSError(domain:"PhotoLab",code:5,userInfo:[NSLocalizedDescriptionKey:"Unreadable preview"])
                }
                RunLoop.main.perform(inModes:[.common,.eventTracking]) {
                    self.rendering=false
                    if id == self.generation {
                        self.photo=image
                        self.status=(r["preview_format"] as? String=="jpeg_sdr_fallback" ? "HDR unavailable · SDR fallback" : "Encoded preview")+" • \(r["ms"] ?? "?") ms"
                        self.previewCompletionWasSuccessful=true
                        self.acceptSizes(r,exact:false)
                    }
                    if self.needsRender { self.render() }
                }
            } catch { RunLoop.main.perform(inModes:[.common,.eventTracking]) { self.rendering=false; if id==self.generation {self.error=error.localizedDescription;self.status="Preview failed";self.previewCompletionWasSuccessful=false;self.sizesPending=false};if self.needsRender {self.render()} } }
        }
    }
    func export() {
        guard ready && !exporting,let source=sourceURL else { return }
        let panel=NSOpenPanel(); panel.title="Choose a folder for the new comparison"
        panel.canChooseDirectories=true; panel.canChooseFiles=false; panel.canCreateDirectories=true
        guard panel.runModal() == .OK, let url=panel.url else { return }
        exporting=true; status="Exporting selected output…"
        let exportControls=controls, exportAdvanced=advanced, exportedKey=timingKey
        exportQueue.async {
            do {
                let worker=try Worker(quality:.utility)
                let r=try worker.request(["op":"export","path":source.path,"settings":exportControls.dictionary,"advanced":exportAdvanced.dictionary,"destination":url.path])
                DispatchQueue.main.async {
                    self.exporting=false
                    if !self.sizesPending && self.status != "Waiting for adjustments to settle…" {self.status="Selected export verified"}
                    if let ms=(r["export_ms"] as? NSNumber)?.intValue {
                        self.exportTimings.removeAll(where:{$0.key==exportedKey})
                        self.exportTimings.append(.init(key:exportedKey,ms:ms))
                        if self.exportTimings.count>50 {self.exportTimings.removeFirst()}
                    }
                    if self.timingKey==exportedKey {self.acceptSizes(r,exact:true)}
                    if let folder=r["folder"] as? String { self.lastOutput=URL(fileURLWithPath:folder); NSWorkspace.shared.open(URL(fileURLWithPath:folder)) }
                    if let path=r["file"] as? String {
                        self.lastJPEG=URL(fileURLWithPath:path)
                        NSWorkspace.shared.open([URL(fileURLWithPath:path)],withApplicationAt:URL(fileURLWithPath:"/System/Applications/Preview.app"),configuration:NSWorkspace.OpenConfiguration())
                    }
                }
            } catch { DispatchQueue.main.async { self.exporting=false; self.error=error.localizedDescription;if !self.sizesPending {self.status="Export failed"} } }
        }
    }
}

struct HDRImage: NSViewRepresentable, Equatable {
    var image: NSImage?
    var hdr: Bool
    static func ==(lhs:HDRImage,rhs:HDRImage)->Bool {lhs.image===rhs.image && lhs.hdr==rhs.hdr}
    func makeNSView(context: Context) -> NSImageView {
        let v=NSImageView(); v.imageScaling = .scaleProportionallyUpOrDown
        v.imageAlignment = .alignCenter; v.animates=false
        v.setContentCompressionResistancePriority(.defaultLow, for:.horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for:.vertical)
        return v
    }
    func updateNSView(_ v: NSImageView, context: Context) {
        if hdr {
            if v.preferredImageDynamicRange != .high {v.preferredImageDynamicRange = .high}
        } else if v.preferredImageDynamicRange != .standard {v.preferredImageDynamicRange = .standard}
        if v.image !== image {v.image=image}
    }
}
final class SliderNavigation:ObservableObject {
    struct Entry { let get:()->Double;let set:(Double)->Void;let range:ClosedRange<Double>;let step:Double }
    @Published var selected:String?
    @Published var scrollTarget:String?
    var outputNames:[String]=[]
    var graphInfluenceVisible=false
    var adjustmentsVisible=true
    var selectionColor:Color {Color(white:0.72)}
    private var entries:[String:Entry]=[:]
    let nativeRegions=SliderHitRegions()
    let rowRegions=SliderHitRegions()
    private var monitor:Any?
    var influence=0.0
    private let groups=[["Saturation","Vibrance","Warmth offset","Tint offset"],
        ["Exposure","Contrast","Highlights","Shadows"],
        ["Tone curve strength","RGB transform strength","RGB residual limit"],
        ["RAW exposure","Preserve highlights","Maximum adjustment","Wavelet noise threshold","Median filter passes","Red CA scale","Blue CA scale"],
        ["Hue saturation","Hue luminance","Hue rotation"],["Sharpen","Smoothing"],
        ["Highlight boost","Maximum headroom","RAW scene scale","Highlight threshold","Transition width"],
        ["Target display peak","Gain map downsample","Gain map quality","Gain map gamma"]]
    private let basic=["Exposure","Contrast","Highlights","Shadows","Saturation","Vibrance","Warmth offset","Tint offset"]
    private let expert=["Tone curve strength","RGB transform strength","RGB residual limit","RAW exposure","Preserve highlights","Maximum adjustment","Wavelet noise threshold","Median filter passes","Red CA scale","Blue CA scale","Hue saturation","Hue luminance","Hue rotation","Sharpen","Smoothing"]
    var order:[String] {(adjustmentsVisible ? basic+expert:[])+outputNames+(graphInfluenceVisible ? ["Neighbor influence"]:[])}
    var selectedValue:Double? {selected.flatMap{entries[$0]?.get()}}
    func register(_ name:String,value:Binding<Double>,range:ClosedRange<Double>,step:Double) {
        entries[name]=Entry(get:{value.wrappedValue},set:{value.wrappedValue=$0},range:range,step:step)
    }
    func adjust(_ name:String,to requested:Double) {
        guard let entry=entries[name] else{return}
        let value=max(entry.range.lowerBound,min(entry.range.upperBound,requested))
        let width=entry.range.upperBound-entry.range.lowerBound
        let delta=(value-entry.get())/max(width,1e-12)
        entry.set(value)
        guard influence>0,abs(delta)>1e-12,name != "Neighbor influence",
              let group=groups.first(where:{$0.contains(name)}),let center=group.firstIndex(of:name) else{return}
        for (i,other) in group.enumerated() where other != name && order.contains(other) {
            guard let target=entries[other] else{continue}
            let w=NeighborInfluence.weight(distance:abs(i-center),amount:influence)
            if w>0 {
                let new=target.get()+delta*w*(target.range.upperBound-target.range.lowerBound)
                target.set(max(target.range.lowerBound,min(target.range.upperBound,new)))
            }
        }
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
        monitor=NSEvent.addLocalMonitorForEvents(matching:[.scrollWheel,.keyDown]){[weak self] event in
            guard let self=self,NSApp.modalWindow==nil,NSApp.keyWindow?.attachedSheet==nil,NSApp.keyWindow?.sheetParent==nil else{return event}
            if event.type == .keyDown {
                guard event.modifierFlags.intersection([.command,.control,.option]).isEmpty else{return event}
                if let responder=NSApp.keyWindow?.firstResponder as? NSTextView,responder.isEditable{return event}
                if (event.keyCode==123 || event.keyCode==124), let name=self.selected, let entry=self.entries[name] {
                    let amount=entry.step*(event.modifierFlags.contains(.shift) ? 1:10)
                    self.adjust(name,to:entry.get()+(event.keyCode==124 ? amount:-amount));return nil
                }
                if event.keyCode==126 || event.keyCode==125 {
                    // Inline curve graph consumes arrows for its own point editing.
                    if self.graphHovering{return event}
                    self.move(event.keyCode==126 ? -1:1)
                    return nil
                }
                return event
            }
            guard event.hasPreciseScrollingDeltas,abs(event.scrollingDeltaX)>abs(event.scrollingDeltaY)*1.2 else{return event}
            if event.momentumPhase != [] {return nil}
            if let hovered=self.hoveredSlider(event) {self.select(hovered)}
            guard let name=self.selected,self.order.contains(name),let entry=self.entries[name] else{return event}
            let width=entry.range.upperBound-entry.range.lowerBound
            let value=entry.get()+Double(event.scrollingDeltaX)*width/550
            self.adjust(name,to:value)
            return nil
        }
    }
    var graphHovering=false
    func remove(){if let m=monitor{NSEvent.removeMonitor(m);monitor=nil}}
}

struct ContinuousSlider: NSViewRepresentable {
    @Binding var value:Double
    let range:ClosedRange<Double>
    let title:String
    let navigation:SliderNavigation
    let onSelect:()->Bool
    let onAdjust:(Double)->Void
    final class Coordinator: NSObject {
        var parent:ContinuousSlider
        init(_ parent:ContinuousSlider){self.parent=parent}
        @objc func changed(_ sender:NSSlider){_ = parent.onSelect();parent.onAdjust(sender.doubleValue)}
    }
    func makeCoordinator()->Coordinator { Coordinator(self) }
    func makeNSView(context:Context)->SelectableNSSlider {
        let slider=SelectableNSSlider(value:value,minValue:range.lowerBound,maxValue:range.upperBound,target:context.coordinator,action:#selector(Coordinator.changed(_:)))
        slider.isContinuous=true;slider.controlSize = .small;slider.trackFillColor=NSColor(white:0.58,alpha:1);slider.didSelect=onSelect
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
        slider.minValue=range.lowerBound;slider.maxValue=range.upperBound
        if abs(slider.doubleValue-value)>1e-10 {slider.doubleValue=value}
    }
    static func dismantleNSView(_ slider:SelectableNSSlider,coordinator:Coordinator) {
        coordinator.parent.navigation.nativeRegions.unregister(coordinator.parent.title,view:slider)
    }
}
struct SliderRowRegion:NSViewRepresentable {
    let title:String
    let registry:SliderHitRegions
    final class Anchor:NSView {
        var name=""
        weak var registry:SliderHitRegions?
        override func hitTest(_ point:NSPoint)->NSView? {nil}
    }
    func makeNSView(context:Context)->Anchor {
        let view=Anchor()
        view.name=title;view.registry=registry
        registry.register(title,view:view)
        return view
    }
    func updateNSView(_ view:Anchor,context:Context) {
        if view.name != title || view.registry !== registry {
            view.registry?.unregister(view.name,view:view)
            view.name=title;view.registry=registry
        }
        registry.register(title,view:view)
    }
    static func dismantleNSView(_ view:Anchor,coordinator:()) {
        view.registry?.unregister(view.name,view:view)
    }
}
struct Knob: View {
    @EnvironmentObject var navigation:SliderNavigation
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var multiplier = 100.0
    var suffix = "%"
    var defaultValue = 0.0
    @State private var draft=""
    @FocusState private var editing:Bool
    var wholeUnits:Bool {multiplier != 1 || ["JPEG quality","HEIC quality","Target display peak","Gain map downsample","Gain map quality","Median filter passes","Wavelet noise threshold"].contains(title)}
    var step:Double {(wholeUnits ? 1:0.01)/multiplier}
    var formatted:String {String(format:wholeUnits ? "%.0f":"%.2f",value*multiplier)}
    func commit() {
        let raw=draft.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:",",with:".")
        if draft != formatted,let number=Double(raw),number.isFinite {navigation.adjust(title,to:number/multiplier)}
        draft=formatted
    }
    var body: some View {
        VStack(alignment:.leading, spacing:3) {
            HStack { Text(title).font(.system(size:12,weight:.medium)).foregroundStyle(navigation.selected==title ? navigation.selectionColor:Color.primary); Spacer()
                TextField(title,text:$draft).labelsHidden().textFieldStyle(.roundedBorder)
                    .font(.system(size:11,design:.monospaced)).multilineTextAlignment(.trailing)
                    .frame(width:wholeUnits ? 45:53).focused($editing)
                    .onSubmit {commit();editing=false}
                    .onChange(of:editing){_,active in if active {navigation.select(title);draft=formatted} else {commit()}}
                    .accessibilityLabel(title+" value")
                if !suffix.isEmpty {Text(suffix).font(.caption2).foregroundStyle(.secondary)}
                Button { navigation.select(title);value=defaultValue } label: {
                    Image(systemName:"arrow.counterclockwise").font(.system(size:11,weight:.medium))
                }.buttonStyle(.plain).foregroundStyle(abs(value-defaultValue)<0.000001 ? Color.secondary : Color(white:0.72))
                 .help("Reset "+title+" to its default")
                 .accessibilityLabel("Reset "+title)
            }
            ContinuousSlider(value:$value,range:range,title:title,navigation:navigation,onSelect:{navigation.selectForClick(title)},onAdjust:{navigation.adjust(title,to:$0)}).frame(height:18).accessibilityLabel(title)
        }
        .padding(5)
        .background(navigation.selected==title ? navigation.selectionColor.opacity(0.10):Color.clear,in:RoundedRectangle(cornerRadius:6))
        .overlay(RoundedRectangle(cornerRadius:6).stroke(navigation.selected==title ? navigation.selectionColor.opacity(0.7):Color.clear,lineWidth:1))
        .background(SliderRowRegion(title:title,registry:navigation.rowRegions).allowsHitTesting(false))
        .id(title)
        .onAppear {navigation.register(title,value:$value,range:range,step:step);draft=formatted}
        .onChange(of:value){_,_ in navigation.register(title,value:$value,range:range,step:step);if !editing {draft=formatted}}
    }
}
struct ContentView: View {
    @StateObject var m=Model()
    @StateObject private var navigation=SliderNavigation()
    @State private var hueSector=0
    @State private var baseline: LearnedBaseline?
    @State private var graphRevision=0
    @State private var showSaveSettings=false
    @State private var newSettingName=""
    @State private var previewProgressStart:TimeInterval?
    @State private var previewProgressComplete=false
    @State private var previewProgressHideTask:Task<Void,Never>?
    enum SidebarMode:Hashable {case curves,hdr,edit,hidden}
    @State private var sidebarMode:SidebarMode = .edit
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:12) {
                Image(systemName:"camera.aperture").font(.system(size:24,weight:.semibold)).foregroundStyle(.primary)
                VStack(alignment:.leading,spacing:2) {
                    Text("SS Photo Lab").font(.system(size:17,weight:.semibold))
                    Text(m.name+(m.originalBytes>0 ? "  ·  "+byteLabel(m.originalBytes):"")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button("Open RAW…") { m.openRaw() }.disabled(m.busy || m.exporting)
                Menu("References") {
                    Button("Choose Reference A…") { m.openReference(slot:0) }
                    Button("Choose Reference B…") { m.openReference(slot:1) }
                }.fixedSize()
                Picker("View",selection:$m.viewMode) {
                    Text("Split").tag(Model.ViewMode.split)
                    Text("Single").tag(Model.ViewMode.single)
                }.pickerStyle(.segmented).labelsHidden().frame(width:140).disabled(!m.hasReference)
                Button {m.undo()} label:{Image(systemName:"arrow.uturn.backward")}
                    .disabled(!m.canUndo).help("Undo (⌘Z)").accessibilityLabel("Undo")
                Button {m.redo()} label:{Image(systemName:"arrow.uturn.forward")}
                    .disabled(!m.canRedo).help("Redo (⇧⌘Z)").accessibilityLabel("Redo")
                Picker("Panel",selection:Binding(get:{sidebarMode},set:{selectSidebar($0)})) {
                    Text(m.curvesTouched ? "Curves •":"Curves").tag(SidebarMode.curves)
                    Text(m.advanced.outputIsHDR ? "HDR •":"HDR").tag(SidebarMode.hdr)
                    Text(m.editTouched ? "Edit •":"Edit").tag(SidebarMode.edit)
                    Text("None").tag(SidebarMode.hidden)
                }.pickerStyle(.segmented).labelsHidden().frame(width:255)
                 .help("Choose right-hand panel. Dots indicate enabled HDR output or Curves/Edit modified since loading or resetting the preset.")
            }.padding(14).background(.ultraThinMaterial)
            Divider()
            sizeStrip
            Divider()
            GeometryReader {geo in
                if sidebarMode == .curves,let learned=baseline {
                    HSplitView {
                        previewArea.frame(minWidth:320,idealWidth:geo.size.width/2,maxWidth:.infinity)
                        curvesPanel(learned).frame(minWidth:420,idealWidth:geo.size.width/2,maxWidth:.infinity)
                    }
                } else {
                    HStack(spacing:0) {
                        previewArea
                        if sidebarMode != .hidden {
                            Divider()
                            adjustmentsSidebar
                        }
                    }
                }
            }
        }.frame(minWidth:1100,minHeight:620)
         .preferredColorScheme(.dark)
         .tint(Color(white:0.60))
         .accentColor(Color(white:0.60))
         .onChange(of:sidebarMode){_,_ in updateOutputNavigation()}
         .onChange(of:m.historyRevision){_,_ in graphRevision+=1}
         .onChange(of:m.advanced.neighborInfluence){_,v in navigation.influence=v ?? 0}
         .onChange(of:m.sizesPending){_,v in updatePreviewProgress(v)}
         .environmentObject(navigation)
         .onReceive(NotificationCenter.default.publisher(for:NSApplication.willTerminateNotification)){_ in m.flushSettings()}
         .onAppear { m.start(); m.installSpaceMonitor();m.installHistoryMonitor();navigation.install();updateOutputNavigation();navigation.influence=m.advanced.neighborInfluence ?? 0;updatePreviewProgress(m.sizesPending) }
         .onDisappear { m.removeSpaceMonitor();m.removeHistoryMonitor(); navigation.remove();previewProgressHideTask?.cancel() }
         .alert("Save current settings",isPresented:$showSaveSettings) {
             TextField("Name",text:$newSettingName)
             Button("Save"){m.saveCurrent(newSettingName)}.disabled(newSettingName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
             Button("Cancel",role:.cancel){}
         } message:{Text("Stored locally with a reusable pipeline JSON preset.")}
         .alert("Photo Lab",isPresented:Binding(get:{m.error != nil},set:{if !$0 {m.error=nil}})) { Button("OK"){m.error=nil} } message:{Text(m.error ?? "")}
    }
    func selectSidebar(_ mode:SidebarMode) {
        if mode == .curves && baseline==nil {
            do {baseline=try LearnedBaseline.load()}
            catch {m.error=error.localizedDescription;return}
        }
        if mode != .curves {
            navigation.graphHovering=false
            navigation.graphInfluenceVisible=false
        }
        sidebarMode=mode
    }
    var previewArea:some View {
        VStack(spacing:0) {
                    HStack(spacing:10) {
                        if m.viewMode == .single {
                            pane(m.singleShowsReference ? "REFERENCE \(m.referenceSlot == 0 ? "A" : "B")" : "LIVE ADJUSTMENTS",
                                 image:m.singleShowsReference ? m.reference : m.photo,
                                 detail:m.singleShowsReference ? m.referenceName : m.name,
                                 isReference:true, single:true)
                        } else {
                            if m.viewMode == .split && m.hasReference {
                                pane("REFERENCE",image:m.reference,detail:m.referenceName,isReference:true)
                            }
                            pane("LIVE ADJUSTMENTS", image:m.photo, detail:m.name)
                        }
                    }.padding(12)
                    .frame(minHeight:140)
                    HStack {
                        Circle().fill(m.ready ? Color(white:0.72) : Color.gray).frame(width:7,height:7)
                        Text(m.status).font(.caption).foregroundStyle(.secondary)
                        if m.busy || m.exporting { ProgressView().controlSize(.small) }
                        Spacer()
                        Toggle("HDR display",isOn:$m.hdrDisplay).toggleStyle(.switch).controlSize(.small)
                        if let url=m.lastOutput { Button("Last export") { NSWorkspace.shared.open(url) }.controlSize(.small) }
                    }.padding(12)
        }.background(Color.black.opacity(0.83))
    }
    func curvesPanel(_ learned:LearnedBaseline)->some View {
        let original=learned.forProfile(defaultProfile:m.advanced.isDefault)
        return BaselineEditor(original:original,advanced:m.advanced,influence:Binding(get:{m.advanced.neighborInfluence ?? 0},set:{m.advanced.neighborInfluence=$0}),onApply:{updated in
            var next=m.advanced
            guard updated.activeProfile==next.activeProfile else{return}
            if next.isDefault {
                next.defaultToneIn=updated.toneIn;next.defaultToneOut=updated.toneOut
                next.defaultCoefficients=updated.coefficients;next.defaultToneBezier=updated.toneBezier
            } else {
                next.toneIn=updated.toneIn;next.toneOut=updated.toneOut
                next.coefficients=updated.coefficients;next.toneBezier=updated.toneBezier
            }
            m.advanced=next
        },onClose:{selectSidebar(.hidden)})
        .id(m.advanced.activeProfile+"-\(graphRevision)")
        .frame(minHeight:340,maxHeight:.infinity)
    }
    var adjustmentsSidebar:some View {
                ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment:.leading,spacing:18) {
                        if sidebarMode == .hdr {
                            hdrSettingsPanel
                        } else {
                        HStack(spacing:8) {
                            Text("ADJUSTMENTS").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                            Spacer()
                            Button("Reset All") {
                                m.resetAll();graphRevision+=1
                            }.controlSize(.small)
                        }
                        VStack(alignment:.leading,spacing:7) {
                            Text("SAVED SETTINGS").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                            Menu {
                                ForEach(m.savedProfiles){profile in
                                    Button(profile.name) {m.loadProfile(profile);graphRevision+=1}
                                }
                                Divider()
                                Button("Save current settings…") {newSettingName="";showSaveSettings=true}.disabled(m.savingProfile)
                                Button("Open saved settings folder") {m.showProfileFolder()}
                            } label: {Label(m.activeProfileName,systemImage:"bookmark").lineLimit(1)}
                            HStack {
                                Button("Save current…") {newSettingName="";showSaveSettings=true}.disabled(m.savingProfile)
                                Spacer()
                                if m.savingProfile {ProgressView().controlSize(.small)}
                            }
                            if !m.profileMessage.isEmpty {Text(m.profileMessage).font(.caption2).foregroundStyle(.secondary)}
                        }.padding(10).background(Color.white.opacity(0.045),in:RoundedRectangle(cornerRadius:8))
                        section("LIGHT · RELATIVE OFFSETS", "sun.max") {
                            Knob(title:"Exposure",value:$m.controls.exposure,range:-2...2,multiplier:1,suffix:" EV")
                            Knob(title:"Contrast",value:$m.controls.contrast,range:-0.5...0.5)
                            Knob(title:"Highlights",value:$m.controls.highlights,range:-1.5...1.5,multiplier:1,suffix:" EV")
                            Knob(title:"Shadows",value:$m.controls.shadows,range:-1.5...1.5,multiplier:1,suffix:" EV")
                        }
                        section("COLOR", "paintpalette") {
                            Knob(title:"Saturation",value:$m.controls.saturation,range:0...0.8,defaultValue:Controls().saturation)
                            Knob(title:"Vibrance",value:$m.controls.vibrance,range:0...1.5,defaultValue:Controls().vibrance)
                            Knob(title:"Warmth offset",value:$m.controls.warmth,range:-1...1)
                            Knob(title:"Tint offset",value:$m.controls.tint,range:-1...1)
                        }
                        advancedControls
                        }
                    }.padding(16)
                }
                .onChange(of:navigation.scrollTarget){_,target in
                    if let target=target {withAnimation(.easeOut(duration:0.15)){proxy.scrollTo(target,anchor:.center)}}
                }
                }
                .id(sidebarMode)
                .frame(width:340).background(.regularMaterial)
    }
    func byteLabel(_ bytes:Int64)->String {
        if bytes>=1_000_000{return String(format:"%.2f MB",Double(bytes)/1_000_000)}
        return String(format:"%.0f KB",Double(bytes)/1000)
    }
    func sizeBar(_ value:Int64,_ maxValue:Int64,_ color:Color)->some View {
        GeometryReader { geo in
            ZStack(alignment:.trailing) {
                Capsule().fill(Color.white.opacity(0.08))
                if value>0 {Capsule().fill(color).frame(width:max(2,geo.size.width*min(1,Double(value)/Double(max(1,maxValue)))))}
            }
        }.frame(height:7)
    }
    var outputControlNames:[String] {
        guard sidebarMode == .hdr && m.advanced.outputIsHDR else{return []}
        return ["Highlight boost","Maximum headroom","RAW scene scale","Highlight threshold","Transition width","Target display peak","Gain map downsample","Gain map quality","Gain map gamma"]
    }
    func updateOutputNavigation() {
        navigation.outputNames=outputControlNames
        navigation.adjustmentsVisible=sidebarMode == .edit
        navigation.repairSelection()
    }
    func qualityPicker(_ title:String,value:Binding<Double>)->some View {
        let current=max(1,min(100,Int(value.wrappedValue.rounded())))
        let values=Array(Set(Array(stride(from:10,through:100,by:10))+[current])).sorted()
        return Picker(title,selection:Binding(get:{current},set:{value.wrappedValue=Double($0)})) {
            ForEach(values,id:\.self){q in Text("Q\(q)").tag(q)}
        }.labelsHidden().frame(width:67).controlSize(.small).help(title)
    }
    var chromaPicker:some View {
        Group {
            if m.advanced.outputSelection=="heic_sdr" {
                Picker("HEIC chroma",selection:$m.advanced.heicChroma) {
                    Text("4:2:0").tag("420");Text("4:2:2").tag("422");Text("4:4:4").tag("444")
                }.help("HEIC chroma sampling")
            } else {
                Picker(m.advanced.outputFamily=="HEIC" ? "HDR source JPEG chroma":"JPEG chroma",selection:$m.advanced.jpegSubsampling) {
                    Text("4:4:4").tag(0);Text("4:2:2").tag(1);Text("4:2:0").tag(2)
                }.help(m.advanced.outputFamily=="HEIC" ? "Chroma of the source Ultra HDR JPEG; Apple controls final HEIC sampling":"JPEG chroma sampling")
            }
        }.labelsHidden().frame(width:80).controlSize(.small)
    }
    var resolutionControls:some View {
                VStack(alignment:.leading,spacing:4) {
                    Text("RESOLUTION").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    HStack(spacing:5) {
                        Picker("Resolution",selection:Binding(get:{m.resolutionChoice},set:{m.setResolution($0)})) {
                            Text("2K").tag(1920);Text("4K").tag(3840);Text("8K").tag(7680);Text("Native").tag(20000);Text("Custom").tag(-1)
                        }.labelsHidden().frame(width:88).controlSize(.small)
                        TextField("Width",value:Binding(get:{m.requestedDimensions.0},set:{m.changeDimension($0,width:true)}),format:.number.grouping(.never))
                            .textFieldStyle(.roundedBorder).frame(width:54).monospacedDigit().help("Output fit-box width in pixels")
                        Text("×").foregroundStyle(.secondary)
                        TextField("Height",value:Binding(get:{m.requestedDimensions.1},set:{m.changeDimension($0,width:false)}),format:.number.grouping(.never))
                            .textFieldStyle(.roundedBorder).frame(width:54).monospacedDigit().help("Output fit-box height in pixels")
                    }
                }.fixedSize(horizontal:true,vertical:false)
    }
    var outputSelectors:some View {
                VStack(alignment:.leading,spacing:4) {
                    Text("FORMAT").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    HStack(spacing:6) {
                        Picker("Format",selection:Binding(get:{m.advanced.outputFamily},set:{m.setOutputFamily($0)})) {
                            Text("JPEG").tag("JPEG");Text("HEIC").tag("HEIC")
                        }.pickerStyle(.segmented).labelsHidden().frame(width:112)
                        qualityPicker(m.advanced.outputFamily=="HEIC" ? "HEIC quality":"JPEG quality",value:m.advanced.outputFamily=="HEIC" ? $m.advanced.heicQuality:$m.advanced.jpegQuality)
                            .disabled(m.advanced.outputSelection=="heic_sdr" && (m.advanced.heicLossless ?? false))
                        chromaPicker
                        if m.advanced.outputSelection=="heic_sdr" {
                            Picker("HEIC bit depth",selection:Binding(get:{m.advanced.heicBitDepth ?? 10},set:{m.advanced.heicBitDepth=$0})) {
                                Text("8-bit").tag(8);Text("10-bit").tag(10)
                            }.labelsHidden().frame(width:80).controlSize(.small)
                        }
                    }
                }.fixedSize(horizontal:true,vertical:false)
    }
    var outputSizeComparison:some View {
        let output=m.outputSizes[m.sizeFormat] ?? 0
        let maximum=max(m.originalBytes,output)
        return HStack(spacing:12) {
                VStack(alignment:.leading,spacing:4) {
                    HStack {
                        Text("OUTPUT").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        if m.advanced.outputSelection != "heic_sdr" {jpegEncodingChecks}
                        Spacer(minLength:8)
                        if m.sizesPending {
                            Text("Rendering...").font(.caption.monospacedDigit().weight(.semibold))
                        } else if output>0 && m.originalBytes>0 {
                            let saved=(1-Double(output)/Double(m.originalBytes))*100
                            Text(String(format:"%.1f%% %@",abs(saved),saved>=0 ? "smaller":"larger")).font(.caption.monospacedDigit().weight(.semibold))
                        } else {Text("—").font(.caption.monospacedDigit())}
                    }
                    sizeBar(output,maximum,Color(white:0.62))
                }.frame(maxWidth:.infinity)
                VStack(alignment:.trailing,spacing:3) {
                    Text(output>0 ? (m.sizesExact ? "":"≈ ")+byteLabel(output):"—")
                        .font(.system(size:13,weight:.semibold,design:.monospaced))
                        .help(m.sizesExact ? "Measured output file size":"≈ Estimated output bytes from the encoded preview, scaled by pixel area")
                    if !m.sizesPending {
                        Text(output==0 && m.originalBytes>0 ? "HDR unavailable" : (m.exporting ? "Exporting…" : m.targetDimensions)).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    }
                }.frame(width:145,alignment:.trailing)
                Button {m.export()} label:{Label("Export",systemImage:"square.and.arrow.down")}
                    .buttonStyle(.borderedProminent).tint(Color(white:0.48))
                    .disabled(!m.ready || m.exporting).fixedSize()
        }.frame(minWidth:m.advanced.outputSelection=="heic_sdr" ? 300:490)
    }
    var jpegEncodingChecks:some View {
        HStack(spacing:8) {
            Toggle("Optimize",isOn:Binding(get:{m.advanced.jpegOptimize ?? true},set:{m.advanced.jpegOptimize=$0})).help(m.advanced.outputFamily=="HEIC" ? "Optimize source JPEG Huffman tables":"Optimize Huffman tables")
            Toggle("Progressive",isOn:Binding(get:{m.advanced.jpegProgressive ?? false},set:{m.advanced.jpegProgressive=$0})).help(m.advanced.outputFamily=="HEIC" ? "Progressive source JPEG scans":"Encode progressive JPEG scans")
        }.controlSize(.small).fixedSize()
    }
    var codecSettingsRow:some View {
        HStack(spacing:10) {
            if m.advanced.outputSelection=="heic_sdr" {
                Text("x265 HEVC").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Picker("Preset",selection:Binding(get:{m.advanced.heicPreset ?? "fast"},set:{m.advanced.heicPreset=$0})) {
                    ForEach(["ultrafast","superfast","veryfast","faster","fast","medium","slow","slower","veryslow","placebo"],id:\.self){Text($0).tag($0)}
                }.frame(width:156).help("x265 speed versus compression efficiency")
                Picker("Tune",selection:Binding(get:{m.advanced.heicTune ?? "ssim"},set:{m.advanced.heicTune=$0})) {
                    ForEach(["psnr","ssim","grain","fastdecode"],id:\.self){Text($0).tag($0)}
                }.frame(width:130)
                Picker("TU intra depth",selection:Binding(get:{m.advanced.heicTU ?? 0},set:{m.advanced.heicTU=$0==0 ? nil:$0})) {
                    Text("Default").tag(0);ForEach(1...4,id:\.self){Text("\($0)").tag($0)}
                }.frame(width:160)
                Picker("Complexity",selection:Binding(get:{m.advanced.heicComplexity ?? -1},set:{m.advanced.heicComplexity=$0<0 ? nil:$0})) {
                    Text("Default").tag(-1);ForEach(Array(stride(from:0,through:100,by:10)),id:\.self){Text("\($0)").tag($0)}
                }.frame(width:155)
                Toggle("Lossless codec",isOn:Binding(get:{m.advanced.heicLossless ?? false},set:{m.advanced.heicLossless=$0})).help("Lossless HEVC coding; RGB conversion and chroma subsampling may still lose information.")
            }
            Spacer(minLength:8)
        }.controlSize(.small).frame(maxWidth:.infinity,alignment:.leading)
    }
    var compactTiming:some View {
        let preview=m.sizesPending ? "Preview … / Encode …" : "Preview "+(m.previewMS.map{"\($0) ms"} ?? "—")+" / Encode "+(m.previewEncodeMS.map{"\($0) ms"} ?? "—")
        let export=m.exporting ? " / Export …" : (m.exportMS.map{" / Export \($0) ms"} ?? "")
        let label=preview+export
        return Text(label).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            .help("Preview total / included encoding portion in milliseconds; actual export time when measured.")
            .accessibilityLabel("Preview total / encode / export")
            .accessibilityValue(label)
    }
    var sizeStrip:some View {
        VStack(spacing:6) {
            ViewThatFits(in:.horizontal) {
                HStack(spacing:12) {
                    outputSelectors
                    Divider().frame(height:34)
                    resolutionControls
                    Divider().frame(height:34)
                    outputSizeComparison
                }
                VStack(spacing:6) {
                    HStack(spacing:12) {
                        outputSelectors
                        Divider().frame(height:34)
                        resolutionControls
                        Spacer(minLength:0)
                    }
                    outputSizeComparison
                }
            }
            if m.advanced.outputSelection=="heic_sdr" {codecSettingsRow}
        }.padding(.horizontal,15).padding(.vertical,7).background(.regularMaterial)
         .onChange(of:m.advanced.outputSelection){_,_ in updateOutputNavigation()}
    }
    var hdrSettingsPanel:some View {
        VStack(alignment:.leading,spacing:18) {
            HStack(spacing:8) {
                Text("HDR SETTINGS").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Toggle("Enable HDR",isOn:Binding(get:{m.advanced.outputIsHDR},set:{enabled in
                    m.setOutputVariant(m.advanced.outputFamily=="JPEG" ? (enabled ? "jpeg_hdr":"jpeg_sdr"):(enabled ? "heic_adaptive":"heic_sdr"))
                })).toggleStyle(.switch).controlSize(.small)
            }
            if m.advanced.outputIsHDR {
                section("HDR MAPPING","sun.horizon") {
                    Knob(title:"Highlight boost",value:$m.controls.hdr,range:0.1...1.8,defaultValue:1)
                    Knob(title:"Maximum headroom",value:$m.advanced.headroom,range:1.1...8,multiplier:1,suffix:"×",defaultValue:4)
                    Knob(title:"RAW scene scale",value:$m.advanced.sceneScale,range:1...8,multiplier:1,suffix:"×",defaultValue:4)
                    Knob(title:"Highlight threshold",value:$m.advanced.threshold,range:0.05...2,multiplier:1,suffix:"",defaultValue:0.65)
                    Knob(title:"Transition width",value:$m.advanced.transition,range:0.05...2,multiplier:1,suffix:"",defaultValue:0.35)
                }
                section("GAIN MAP ENCODING","slider.horizontal.3") {
                    Picker("Ultra HDR preset",selection:$m.advanced.encoderPreset) {
                        Text("Realtime").tag(0);Text("Best quality").tag(1)
                    }
                    Toggle("RGB gain map",isOn:$m.advanced.multiChannel)
                    Knob(title:"Target display peak",value:$m.advanced.displayNits,range:203...10000,multiplier:1,suffix:" nits",defaultValue:812)
                    Knob(title:"Gain map downsample",value:$m.advanced.mapScale,range:1...128,multiplier:1,suffix:"×",defaultValue:4)
                    Knob(title:"Gain map quality",value:$m.advanced.mapQuality,range:0...100,multiplier:1,suffix:"",defaultValue:85)
                    Knob(title:"Gain map gamma",value:$m.advanced.mapGamma,range:0.01...10,multiplier:1,suffix:"",defaultValue:1)
                }
                section("CONTENT BOOST","sun.max") {
                    HStack {
                        Toggle("Min content boost",isOn:Binding(get:{m.advanced.minContentBoost != nil},set:{m.advanced.minContentBoost=$0 ? 1:nil}))
                        if m.advanced.minContentBoost != nil {
                            TextField("Min content boost",value:Binding(get:{m.advanced.minContentBoost ?? 1},set:{m.advanced.minContentBoost=max(0.001,$0)}),format:.number.precision(.fractionLength(0...3))).frame(width:65)
                        }
                    }
                    HStack {
                        Toggle("Max content boost",isOn:Binding(get:{m.advanced.maxContentBoost != nil},set:{m.advanced.maxContentBoost=$0 ? 4:nil}))
                        if m.advanced.maxContentBoost != nil {
                            TextField("Max content boost",value:Binding(get:{m.advanced.maxContentBoost ?? 4},set:{m.advanced.maxContentBoost=max(0.001,$0)}),format:.number.precision(.fractionLength(0...3))).frame(width:65)
                        }
                    }
                    Text("Off = automatic gain-map recommendation").font(.caption2).foregroundStyle(.secondary)
                }
                if m.advanced.outputFamily=="HEIC" {
                    section("HEIC HDR","photo") {
                        Picker("HDR variant",selection:Binding(get:{m.advanced.outputSelection},set:{m.setOutputVariant($0)})) {
                            Text("Adaptive").tag("heic_adaptive");Text("PQ 10-bit").tag("heic_pq")
                        }
                        HStack {
                            Text("Source JPEG quality").font(.caption)
                            Spacer()
                            qualityPicker("HDR source JPEG quality",value:$m.advanced.jpegQuality)
                        }
                        Text("HDR HEIC uses Apple's encoder and the source Ultra HDR JPEG.").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("Enable HDR to reveal the HDR mapping and gain-map encoding controls.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    var advancedControls: some View {
        Group {
            section("LEARNED BASELINE", "chart.xyaxis.line") {
                Text(m.advanced.isDefault ? "Default: identity tone curve and zero RGB regression." : "Exact V1 curve + RGB regression. These are applied before your Basic adjustments.").font(.caption).foregroundStyle(.secondary)
                Knob(title:"Tone curve strength",value:$m.advanced.toneStrength,range:0...1.5,defaultValue:1)
                Knob(title:"RGB transform strength",value:$m.advanced.colorStrength,range:0...2,defaultValue:1)
                Knob(title:"RGB residual limit",value:$m.advanced.residualLimit,range:0...0.5,defaultValue:0.18)
                Button("Restore active curve & matrix") {
                    if m.advanced.isDefault {
                        m.advanced.defaultToneIn=nil;m.advanced.defaultToneOut=nil;m.advanced.defaultCoefficients=nil;m.advanced.defaultToneBezier=nil
                    } else {
                        m.advanced.toneIn=nil;m.advanced.toneOut=nil;m.advanced.coefficients=nil;m.advanced.toneBezier=nil
                    }
                    graphRevision+=1
                }.controlSize(.small)
            }
            section("RAW DEVELOPMENT", "camera.aperture") {
                Text("RAW changes re-develop the original (several seconds).").font(.caption).foregroundStyle(.secondary)
                Picker("White balance",selection:$m.advanced.wb) {
                    Text("As Shot").tag("camera");Text("Auto").tag("auto");Text("Daylight").tag("daylight")
                }
                Picker("Demosaic",selection:$m.advanced.demosaic) {
                    Text("LibRaw default").tag(-1)
                    ForEach(Array(["Linear","VNG","PPG","AHD","DCB","Modified AHD","AFD","VCD","VCD + AHD","LMMSE","AMaZE","DHT","AAHD"].enumerated()),id:\.offset) { i,name in Text(name).tag(i) }
                }
                Picker("Highlight recovery",selection:$m.advanced.highlightMode) {
                    Text("Clip").tag(0);Text("Ignore").tag(1);Text("Blend").tag(2);Text("Reconstruct").tag(5)
                }
                Picker("FBDD denoise",selection:$m.advanced.fbdd) {
                    Text("Off").tag(0);Text("Light").tag(1);Text("Full").tag(2)
                }
                Toggle("Auto brightness",isOn:$m.advanced.autoBright)
                Knob(title:"RAW exposure",value:$m.advanced.rawEV,range:-2...3,multiplier:1,suffix:" EV")
                Knob(title:"Preserve highlights",value:$m.advanced.rawPreserve,range:0...1)
                Knob(title:"Maximum adjustment",value:$m.advanced.rawMaximum,range:0...1,defaultValue:0.75)
                Knob(title:"Wavelet noise threshold",value:$m.advanced.noise,range:0...1000,multiplier:1,suffix:"")
                Knob(title:"Median filter passes",value:$m.advanced.median,range:0...5,multiplier:1,suffix:"")
                Knob(title:"Red CA scale",value:$m.advanced.caRed,range:0.98...1.02,multiplier:1000,suffix:"‰",defaultValue:1)
                Knob(title:"Blue CA scale",value:$m.advanced.caBlue,range:0.98...1.02,multiplier:1000,suffix:"‰",defaultValue:1)
            }
            section("INDIVIDUAL COLOR RANGES", "paintpalette") {
                Text("12 interpolated OKLab hue sectors. Zero is unchanged.").font(.caption).foregroundStyle(.secondary)
                Picker("Hue angle",selection:$hueSector) {
                    ForEach(0..<12,id:\.self) { n in
                        Text("\(n*30)°").tag(n)
                    }
                }
                .onChange(of:hueSector){_,v in
                    navigation.register("Hue saturation",value:$m.advanced.hueSaturation[v],range:-1...2,step:0.01)
                    navigation.register("Hue luminance",value:$m.advanced.hueLuminance[v],range:-0.25...0.25,step:0.01)
                    navigation.register("Hue rotation",value:$m.advanced.hueShift[v],range:-60...60,step:0.01)
                }
                Knob(title:"Hue saturation",value:$m.advanced.hueSaturation[hueSector],range:-1...2)
                Knob(title:"Hue luminance",value:$m.advanced.hueLuminance[hueSector],range:-0.25...0.25)
                Knob(title:"Hue rotation",value:$m.advanced.hueShift[hueSector],range:-60...60,multiplier:1,suffix:"°")
                Button("Reset all hue sectors") {
                    m.advanced.hueSaturation=Array(repeating:0,count:12)
                    m.advanced.hueLuminance=Array(repeating:0,count:12)
                    m.advanced.hueShift=Array(repeating:0,count:12)
                }.controlSize(.small)
            }
            section("DETAIL", "viewfinder") {
                Knob(title:"Sharpen",value:$m.advanced.sharpen,range:0...2)
                Knob(title:"Smoothing",value:$m.advanced.smooth,range:0...1)
            }
            section("EXPORT · TEST ONLY", "square.and.arrow.down") {
                Text("Choose JPEG or HEIC, resolution, quality and chroma in the top bar; edit HDR with the HDR sidebar button. Preview uses the actual selected encoder at 1440px.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    func updatePreviewProgress(_ pending:Bool) {
        previewProgressHideTask?.cancel()
        if pending {
            if previewProgressStart==nil {previewProgressStart=ProcessInfo.processInfo.systemUptime}
            previewProgressComplete=false
        } else if previewProgressStart != nil {
            previewProgressStart=nil
            guard m.previewCompletionWasSuccessful else {
                previewProgressComplete=false;return
            }
            previewProgressComplete=true
            previewProgressHideTask=Task { @MainActor in
                try? await Task.sleep(for:.milliseconds(100))
                guard !Task.isCancelled else{return}
                previewProgressComplete=false
            }
        }
    }
    var previewProgressLine:some View {
        TimelineView(.animation(minimumInterval:1.0/60,paused:previewProgressStart==nil)) { _ in
            let progress=previewProgressComplete ? 1.0 : previewProgressStart.map {
                min(1,max(0,(ProcessInfo.processInfo.systemUptime-$0)/10))
            } ?? 0
            GeometryReader {geo in
                Rectangle().fill(Color.white)
                    .frame(width:geo.size.width*progress,height:2)
                    .frame(maxWidth:.infinity,alignment:.leading)
            }
        }.frame(height:2).accessibilityHidden(true)
    }
    func pane(_ label:String,image:NSImage?,detail:String,isReference:Bool=false,single:Bool=false) -> some View {
        VStack(spacing:8) {
            HStack {
                Text(label).font(.caption2.weight(.bold)).tracking(1).foregroundStyle(.primary)
                Spacer()
                if single {
                    Label(m.singleShowsReference ? "Release Space to return" : "Hold Space to compare",
                          systemImage:"space").font(.caption).foregroundStyle(.secondary)
                }
                if isReference {
                    Picker("Reference",selection:$m.referenceSlot) {
                        Text("A").tag(0)
                        Text("B").tag(1)
                    }.pickerStyle(.segmented).labelsHidden().frame(width:88)
                    Button("Change…") { m.openReference(slot:m.referenceSlot) }.controlSize(.small)
                }
            }.frame(height:26)
            ZStack {
                Color.black
                if image != nil { HDRImage(image:image,hdr:m.hdrDisplay).equatable() }
                else { VStack(spacing:12) { Image(systemName:"photo.on.rectangle.angled").font(.system(size:40)).foregroundStyle(.secondary); Text(isReference && (!single || m.singleShowsReference) ? "Choose Reference \(m.referenceSlot == 0 ? "A" : "B")" : (m.busy ? "Developing RAW…" : "Open a camera RAW photograph")).foregroundStyle(.secondary) } }
            }.clipShape(RoundedRectangle(cornerRadius:8))
            if !isReference || (single && !m.singleShowsReference) {
                previewProgressLine
            } else {
                Color.clear.frame(height:2).accessibilityHidden(true)
            }
            if !isReference || (single && !m.singleShowsReference) {
                ViewThatFits(in:.horizontal) {
                    HStack(spacing:8) {
                        Text(detail).lineLimit(1).font(.caption2).foregroundStyle(.secondary)
                        Text("·").foregroundStyle(.secondary)
                        compactTiming
                    }
                    VStack(spacing:2) {
                        Text(detail).lineLimit(1).font(.caption2).foregroundStyle(.secondary)
                        compactTiming
                    }
                }
            } else {Text(detail).lineLimit(1).font(.caption2).foregroundStyle(.secondary)}
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    func section<V:View>(_ title:String,_ icon:String,@ViewBuilder content:()->V)->some View {
        VStack(alignment:.leading,spacing:10) {
            Label(title,systemImage:icon).font(.caption2.weight(.semibold)).foregroundStyle(.primary)
            content()
        }.padding(12).background(Color.white.opacity(0.045),in:RoundedRectangle(cornerRadius:10))
    }
}
final class GraphTrackingView:NSView {
    var hover:((CGPoint)->Void)?
    var exit:(()->Void)?
    var begin:((CGPoint)->Void)?
    var drag:((CGPoint)->Void)?
    var end:(()->Void)?
    var doubleClick:((CGPoint)->Void)?
    var arrow:((Double)->Void)?
    private var tracking:NSTrackingArea?
    override var isFlipped:Bool{true}
    override var acceptsFirstResponder:Bool{true}
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old=tracking{removeTrackingArea(old)}
        let area=NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.mouseMoved,.activeInKeyWindow,.inVisibleRect,.enabledDuringMouseDrag],owner:self)
        tracking=area;addTrackingArea(area)
    }
    func local(_ event:NSEvent)->CGPoint {convert(event.locationInWindow,from:nil)}
    override func mouseEntered(with event:NSEvent) {window?.makeFirstResponder(self);hover?(local(event))}
    override func mouseMoved(with event:NSEvent) {window?.makeFirstResponder(self);hover?(local(event))}
    override func mouseExited(with event:NSEvent) {exit?()}
    override func mouseDown(with event:NSEvent) {
        window?.makeFirstResponder(self)
        let loc=local(event)
        hover?(loc)
        if event.clickCount==2 {doubleClick?(loc)}
        else {begin?(loc)}
    }
    override func mouseDragged(with event:NSEvent) {drag?(local(event))}
    override func mouseUp(with event:NSEvent) {end?()}
    override func keyDown(with event:NSEvent) {
        if event.keyCode==126 || event.keyCode==125 {
            arrow?((event.keyCode==126 ? 1.0:-1.0)*(event.modifierFlags.contains(.shift) ? 5:1))
        } else {super.keyDown(with:event)}
    }
}
struct GraphInteraction:NSViewRepresentable {
    let hover:(CGPoint)->Void
    let exit:()->Void
    let begin:(CGPoint)->Void
    let drag:(CGPoint)->Void
    let end:()->Void
    let doubleClick:(CGPoint)->Void
    let arrow:(Double)->Void
    func makeNSView(context:Context)->GraphTrackingView {GraphTrackingView()}
    func updateNSView(_ v:GraphTrackingView,context:Context) {
        v.hover=hover;v.exit=exit;v.begin=begin;v.drag=drag;v.end=end;v.doubleClick=doubleClick;v.arrow=arrow
    }
}

struct BaselineEditor: View {
    let original: LearnedBaseline
    let onApply:(AdvancedSettings)->Void
    let onClose:()->Void
    @EnvironmentObject var navigation:SliderNavigation
    @Binding var influence:Double
    @State private var draft: AdvancedSettings
    @State private var tab=0
    @State private var logarithmic=false
    @State private var rgbRange=0.5
    @State private var rgbChannel = -1
    @State private var selected: PointID?
    @State private var hovering=false
    @State private var dragging=false
    struct PointID: Equatable,Hashable { let row:Int;let channel:Int }
    init(original:LearnedBaseline,advanced:AdvancedSettings,influence:Binding<Double>,onApply:@escaping(AdvancedSettings)->Void,onClose:@escaping()->Void) {
        self.original=original;self.onApply=onApply; self.onClose=onClose;_influence=influence
        var a=advanced
        a.toneIn=a.activeToneIn ?? original.toneIn
        a.toneOut=a.activeToneOut ?? original.toneOut
        a.coefficients=a.activeCoefficients ?? original.coefficients
        a.toneBezier=nil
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
            return id.channel==0 && id.row<draft.toneIn!.count ? id:nil
        }
        return id.row<13 && (0..<3).contains(id.channel) ? id:nil
    }
    let terms=["Constant","Luminance","Luminance²","Red − L","Green − L","Blue − L","(Red − L) × L","(Green − L) × L","(Blue − L) × L","(Red − L)²","(Green − L)²","(Blue − L)²","(Red − L) × (Blue − L)"]
    let shortTerms=["1","L","L²","R−L","G−L","B−L","RL","GL","BL","R²","G²","B²","RB"]
    let colors:[Color]=[Color(white:0.90),Color(white:0.66),Color(white:0.42)]
    let channels=["Red","Green","Blue"]
    func scaleX(_ x:Double)->Double { logarithmic ? log1p(x*10000)/log1p(10000) : x }
    func unscaleX(_ u:Double)->Double { logarithmic ? expm1(u*log1p(10000))/10000 : u }
    func originalValue(_ x:Double)->Double {
        let xs=original.toneIn,ys=original.toneOut
        if x<=xs[0]{return ys[0]}
        if x>=xs.last!{return ys.last!}
        let i=max(0,(xs.firstIndex(where:{$0>x}) ?? xs.count-1)-1)
        let t=(x-xs[i])/(xs[i+1]-xs[i])
        return ys[i]+t*(ys[i+1]-ys[i])
    }
    func point(_ id:PointID,_ size:CGSize)->CGPoint {
        if tab==0 {
            return CGPoint(x:scaleX(draft.toneIn![id.row])*size.width,y:(1-draft.toneOut![id.row])*size.height)
        }
        let value=draft.coefficients![id.row][id.channel]
        return CGPoint(x:Double(id.row)/12*size.width,y:(1-(value+rgbRange)/(2*rgbRange))*size.height)
    }
    var ids:[PointID] {
        if tab==0 {
            let anchors=draft.toneIn!.indices.map{PointID(row:$0,channel:0)}
            return anchors
        }
        return (0..<13).flatMap { row in (0..<3).filter{rgbChannel == -1 || rgbChannel==$0}.map{PointID(row:row,channel:$0)} }
    }
    func nearest(_ location:CGPoint,_ size:CGSize)->PointID? {
        ids.min { a,b in
            let pa=point(a,size),pb=point(b,size)
            return hypot(pa.x-location.x,pa.y-location.y)<hypot(pb.x-location.x,pb.y-location.y)
        }
    }
    func dragPoint(_ id:PointID,_ location:CGPoint,_ size:CGSize) {
        let x=max(0,min(1,Double(location.x/size.width))),y=max(0,min(1,Double(1-location.y/size.height)))
        if tab==0 {
            let i=id.row
            let lower=i==0 ? 0 : draft.toneIn![i-1]+1e-9
            let upper=i==draft.toneIn!.count-1 ? 1 : draft.toneIn![i+1]-1e-9
            draft.toneIn![i]=max(lower,min(upper,unscaleX(x)))
            draft.toneOut=NeighborInfluence.moveCurve(draft.toneOut!,index:i,to:y,amount:navigation.influence)
        } else {
            draft.coefficients![id.row][id.channel]=max(-10,min(10,(2*y-1)*rgbRange))
        }
    }
    func increment(_ amount:Double) {
        guard hovering,let id=activeSelection else{return}
        if tab==0 {
            draft.toneOut=NeighborInfluence.moveCurve(draft.toneOut!,index:id.row,to:draft.toneOut![id.row]+amount*0.0025,amount:navigation.influence)
        }
        else { draft.coefficients![id.row][id.channel]=max(-10,min(10,draft.coefficients![id.row][id.channel]+amount*rgbRange/250)) }
    }
    func resetSelected() {
        guard let id=activeSelection else{return}
        if tab==0 {
            let i=id.row
            let lower=i==0 ? 0 : draft.toneIn![i-1]+1e-9
            let upper=i==draft.toneIn!.count-1 ? 1 : draft.toneIn![i+1]-1e-9
            if draft.toneIn!.count==original.toneIn.count {
                draft.toneIn![i]=max(lower,min(upper,original.toneIn[i]));draft.toneOut![i]=original.toneOut[i]
            } else {draft.toneOut![i]=originalValue(draft.toneIn![i])}
        } else {draft.coefficients![id.row][id.channel]=original.coefficients[id.row][id.channel]}
    }
    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            HStack {
                Text(draft.isDefault ? "Default baseline" : "Learned baseline").font(.system(size:13,weight:.semibold))
                Spacer()
                Picker("Model",selection:$tab) {Text("Luminance").tag(0);Text("RGB").tag(1)}
                    .pickerStyle(.segmented).labelsHidden().frame(width:160)
                    .onChange(of:tab){_,_ in selected=nil;dragging=false;hovering=false;navigation.graphHovering=false}
                Text(tab==0 ? "\(draft.toneIn!.count) points" : "39 coeffs").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button {onClose()} label:{Image(systemName:"xmark.circle.fill")}.buttonStyle(.plain).help("Close live graph editor")
            }
            if tab==0 {
                HStack {
                    Text("OUTPUT LUMINANCE").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer(minLength:6)
                    Knob(title:"Neighbor influence",value:$influence,range:0...1)
                        .frame(width:200)
                        .help("Spread movement into adjacent luminance points and nearby sliders")
                        .onAppear{navigation.graphInfluenceVisible=true}
                        .onDisappear{navigation.graphInfluenceVisible=false;navigation.repairSelection()}
                    Picker("Input scale",selection:$logarithmic){
                        Text("Shadow detail").tag(true);Text("Linear").tag(false)
                    }.pickerStyle(.segmented).labelsHidden().frame(width:180)
                }
            } else {
                HStack {
                    Picker("Channel",selection:$rgbChannel) {
                        Text("All").tag(-1);Text("Red").tag(0);Text("Green").tag(1);Text("Blue").tag(2)
                    }.pickerStyle(.segmented).labelsHidden().frame(width:270)
                        .onChange(of:rgbChannel){_,_ in selected=nil}
                    Spacer()
                    Picker("Range",selection:$rgbRange){
                        ForEach([0.1,0.25,0.5,1,2,5,10],id:\.self){r in Text("±\(r.formatted())").tag(r)}
                    }.frame(width:130)
                }
            }
            HStack(alignment:.center,spacing:8) {
                VStack {
                    ForEach(0..<5,id:\.self){i in
                        Text(tab==0 ? String(format:"%.2f",1-Double(i)/4) : String(format:"%+.2f",rgbRange*(1-Double(i)/2)))
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        if i<4 {Spacer()}
                    }
                }.frame(width:47)
                VStack(spacing:5) {
                    chart.frame(minHeight:135)
                    HStack {
                        if tab==0 {
                            ForEach(0..<5,id:\.self){i in
                                Text(unscaleX(Double(i)/4).formatted(.number.precision(.fractionLength(0...4))))
                                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                if i<4 {Spacer()}
                            }
                        } else {
                            ForEach(shortTerms.indices,id:\.self){i in
                                Text(shortTerms[i]).font(.caption2.monospaced()).foregroundStyle(.secondary)
                                if i<12{Spacer()}
                            }
                        }
                    }
                }
            }
            Text(tab==0 ? "INPUT LUMINANCE · direct edits with neighbor influence" : "REGRESSION FEATURE · R solid / G dashed / B dotted")
                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary).frame(maxWidth:.infinity)
            HStack {
                if let id=activeSelection {
                    if tab==0 {
                        Text("Point \(id.row+1) · In \(draft.toneIn![id.row].formatted(.number.precision(.fractionLength(0...7)))) → Out \(draft.toneOut![id.row].formatted(.number.precision(.fractionLength(0...7))))").font(.system(.caption,design:.monospaced))
                    } else {
                        Text("\(channels[id.channel]) · \(terms[id.row]) · \(draft.coefficients![id.row][id.channel].formatted(.number.precision(.fractionLength(0...9))))").font(.system(.caption,design:.monospaced))
                    }
                    Spacer()
                    Button("Reset point"){resetSelected()}
                } else {
                    Text("Hover any point to inspect its value.").font(.caption).foregroundStyle(.secondary);Spacer()
                }
            }.padding(6).background(Color.white.opacity(0.05),in:RoundedRectangle(cornerRadius:6))
            HStack {
                Button("Restore original") {
                    draft.toneIn=original.toneIn;draft.toneOut=original.toneOut;draft.coefficients=original.coefficients
                    draft.toneBezier=nil
                }.controlSize(.small)
                Spacer()
                Text("Hover + ↑↓ · Shift coarse · live after 300 ms").font(.caption2).foregroundStyle(.secondary)
            }
        }.padding(10).background(.regularMaterial)
         .onChange(of:draft){_,v in if valid {onApply(v)}}
         .onDisappear{navigation.graphHovering=false}
    }
    var chart:some View {
        GeometryReader { geo in
            let size=geo.size
            ZStack {
                RoundedRectangle(cornerRadius:6).fill(Color.black.opacity(0.28))
                Canvas { ctx,sz in
                    for i in 0...4 {
                        let x=sz.width*Double(i)/4,y=sz.height*Double(i)/4
                        var grid=Path()
                        grid.move(to:CGPoint(x:x,y:0));grid.addLine(to:CGPoint(x:x,y:sz.height))
                        grid.move(to:CGPoint(x:0,y:y));grid.addLine(to:CGPoint(x:sz.width,y:y))
                        ctx.stroke(grid,with:.color(.gray.opacity(0.2)),lineWidth:1)
                    }
                    let groups=tab==0 ? [0] : (rgbChannel == -1 ? [0,1,2] : [rgbChannel])
                    if tab==0 {
                        var reference=Path()
                        for i in original.toneIn.indices {
                            let p=CGPoint(x:scaleX(original.toneIn[i])*sz.width,y:(1-original.toneOut[i])*sz.height)
                            if i==0{reference.move(to:p)}else{reference.addLine(to:p)}
                        }
                        ctx.stroke(reference,with:.color(.gray.opacity(0.7)),style:StrokeStyle(lineWidth:1.2,dash:[4,4]))
                    }
                    for ch in groups {
                        let points=ids.filter{$0.channel==ch}
                        let color=tab==0 ? Color(white:0.72) : colors[ch]
                        var line=Path()
                        for (i,id) in points.enumerated() {
                            let p=point(id,sz)
                            if i==0{line.move(to:p)}else{line.addLine(to:p)}
                        }
                        ctx.stroke(line,with:.color(color.opacity(0.85)),style:StrokeStyle(lineWidth:1.8,dash:tab==0 || ch==0 ? []:ch==1 ? [6,3]:[2,3]))
                        for id in points {
                            let p=point(id,sz)
                            let radius:CGFloat=selected==id ? 6:3.2
                            let marker=Path(ellipseIn:CGRect(x:p.x-radius,y:p.y-radius,width:2*radius,height:2*radius))
                            ctx.fill(marker,with:.color(color))
                            if selected==id {ctx.stroke(marker,with:.color(.white),lineWidth:1.8)}
                        }
                    }
                }
                .accessibilityLabel(tab==0 ? "Interactive luminance curve graph" : "Interactive RGB coefficient graph")
                GraphInteraction(hover:{location in
                    hovering=true;navigation.graphHovering=true
                    if !dragging {
                        selected=nearest(location,size)
                    }
                },exit:{hovering=false;navigation.graphHovering=false},
                begin:{location in
                    selected=nearest(location,size);dragging=true;hovering=true;navigation.graphHovering=true
                },drag:{location in if let id=activeSelection {dragPoint(id,location,size)}},
                end:{dragging=false},
                doubleClick:{location in dragging=false;selected=nearest(location,size)},
                arrow:{amount in increment(amount)})
                .accessibilityLabel("Interactive graph mouse tracking")
            }
            .contentShape(Rectangle())
        }.padding(5)
    }
}

@main struct PhotoLabApp: App {
    var body: some Scene {
        WindowGroup("SS Photo Lab") { ContentView() }.defaultSize(width:1280,height:780).restorationBehavior(.disabled)
    }
}
