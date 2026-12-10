import Foundation

/// Persistent per-photo editor state. Undo/redo history is intentionally
/// separate and session-local.
struct PhotoEditState:Codable,Equatable {
    var controls:Controls
    var advanced:AdvancedSettings
    var profile:UUID?
    var editTouched:Bool
    var curvesTouched:Bool
    /// Already-developed sources start neutral, preserving compression and
    /// resolution settings rather than applying the previous RAW look.
    var compressionDefaults:Self {
        var config=AdvancedSettings.defaults
        OutputFavorite(advanced,hdrStrength:controls.hdr).restore(&config)
        config.formatFavorites=advanced.formatFavorites
        config.outputFormat=advanced.outputFamily=="HEIC" ? "heic_sdr":"jpeg_sdr"
        config.syncFavorites(hdrStrength:1)
        return Self(controls:Controls(),advanced:config,profile:UnsavedSettings.selectionID,editTouched:false,curvesTouched:false)
    }
}

struct PersistedFilmstrip:Codable,Equatable {
    struct Record:Codable,Equatable {
        let id:UUID
        let source:URL
        let state:PhotoEditState
        let opened:Bool
        let exportedURL:URL?
        let rendered:Bool
        // Optional so manifests written before review marks remain readable.
        var disposition:PhotoDisposition?=nil
        var virtualCopy:VirtualPhotoCopy?=nil
        var reference:PhotoReference?=nil
    }
    let version:Int
    let entries:[Record]
    let selectedID:UUID?
    init(entries:[Record],selectedID:UUID?) {
        version=1;self.entries=entries;self.selectedID=selectedID
    }
    static var localURL:URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SS Photo Lab/Filmstrip.json")
    }
}

/// The latest edits that do not match their selected saved preset.
struct UnsavedSettings:Codable,Equatable {
    static let selectionID=UUID(uuidString:"DB7A3712-6088-48E6-9FA5-92E874E72C64")!
    static let name="Last unsaved"
    var controls:Controls
    var advanced:AdvancedSettings
    var editTouched:Bool
    var curvesTouched:Bool

    init(controls:Controls,advanced:AdvancedSettings,editTouched:Bool,curvesTouched:Bool) {
        self.controls=controls
        self.advanced=advanced
        self.advanced.syncFavorites(hdrStrength:controls.hdr)
        self.editTouched=editTouched
        self.curvesTouched=curvesTouched
    }
    func matches(controls:Controls,advanced:AdvancedSettings)->Bool {
        var normalized=advanced
        normalized.syncFavorites(hdrStrength:controls.hdr)
        return self.controls==controls && self.advanced==normalized
    }
}

/// The desktop editor reads this portion of a portable photo sidecar.
struct PhotoLabSidecar:Decodable {
    let photoLabSidecarVersion:Int
    let editorSettings:UnsavedSettings
    let sourceFile:String?
    let sourcePath:String?
    let outputFile:String?
    let virtualCopy:VirtualPhotoCopy?
    enum CodingKeys:String,CodingKey {
        case photoLabSidecarVersion="photo_lab_sidecar_version"
        case editorSettings="editor_settings"
        case sourceFile="source_file"
        case sourcePath="source_path"
        case outputFile="output_file"
        case virtualCopy="virtual_copy"
    }
}

/// Coalesces rapid slider changes. JSON encoding and preferences writes run
/// on a utility queue; only the most recent pending snapshot is written.
final class SettingsWriter {
    struct Snapshot {
        let controls:Controls
        let advanced:AdvancedSettings
        let editTouched:Bool
        let curvesTouched:Bool
        var lastUnsaved:UnsavedSettings?=nil
        var filmstrip:PersistedFilmstrip?=nil
    }
    private let defaults:UserDefaults
    private let filmstripURL:URL?
    private let onFilmstripError:((Error)->Void)?
    init(defaults:UserDefaults = .standard,filmstripURL:URL?=nil,onFilmstripError:((Error)->Void)?=nil) {
        self.defaults=defaults;self.filmstripURL=filmstripURL;self.onFilmstripError=onFilmstripError
    }
    func loadFilmstrip() throws ->PersistedFilmstrip? {
        guard let url=filmstripURL,FileManager.default.fileExists(atPath:url.path) else{return nil}
        let record=try JSONDecoder().decode(PersistedFilmstrip.self,from:Data(contentsOf:url))
        guard record.version==1 else {
            throw NSError(domain:"PhotoLab",code:10,userInfo:[NSLocalizedDescriptionKey:"Unsupported filmstrip file version"])
        }
        return record
    }
    private let queue=DispatchQueue(label:"PhotoLab.settings",qos:.utility)
    private let lock=NSLock()
    private var pending:Snapshot?
    private var running=false
    private var lastWrittenUnsaved:UnsavedSettings?
    private var wroteUnsaved=false
    private var lastWrittenFilmstrip:PersistedFilmstrip?

    func submit(_ snapshot:Snapshot) {
        lock.lock()
        pending=snapshot
        let start = !running
        if start {running=true}
        lock.unlock()
        if start {queue.async{self.drain()}}
    }
    private func drain() {
        while true {
            lock.lock()
            guard let snapshot=pending else {
                running=false;lock.unlock();return
            }
            pending=nil
            lock.unlock()
            var advanced=snapshot.advanced
            advanced.syncFavorites(hdrStrength:snapshot.controls.hdr)
            let encoder=JSONEncoder()
            if let data=try? encoder.encode(snapshot.controls) {defaults.set(data,forKey:"controls")}
            if let data=try? encoder.encode(advanced) {defaults.set(data,forKey:"advanced")}
            defaults.set(snapshot.editTouched,forKey:"editTouched")
            defaults.set(snapshot.curvesTouched,forKey:"curvesTouched")
            if !wroteUnsaved || lastWrittenUnsaved != snapshot.lastUnsaved {
                if let unsaved=snapshot.lastUnsaved {
                    if let data=try? encoder.encode(unsaved) {defaults.set(data,forKey:"lastUnsavedSettings")}
                } else {defaults.removeObject(forKey:"lastUnsavedSettings")}
                lastWrittenUnsaved=snapshot.lastUnsaved;wroteUnsaved=true
            }
            if let filmstrip=snapshot.filmstrip,let url=filmstripURL,filmstrip != lastWrittenFilmstrip {
                do {
                    try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
                    try encoder.encode(filmstrip).write(to:url,options:[.atomic])
                    lastWrittenFilmstrip=filmstrip
                } catch {onFilmstripError?(error)}
            }
        }
    }
    func flush() {queue.sync {}}
}

// Text clipboard envelope; the effective pipeline preset is for external tools.
struct SharedPhotoSettings:Decodable {
    let editor_settings:UnsavedSettings
}
