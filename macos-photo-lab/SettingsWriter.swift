import Foundation
import AppKit

/// Persistent per-photo editor state. Undo/redo history is intentionally
/// separate and session-local.
struct PhotoEditState:Codable,Equatable {
    var controls:Controls
    var advanced:AdvancedSettings
    var profile:UUID?
    var editTouched:Bool
    var curvesTouched:Bool
    /// Auto brightness starts fresh even when other edits carry over.
    var inheritedEdits:Self {
        var next=self
        next.advanced.autoBright=AdvancedSettings.defaultAutoBright
        return next
    }
    /// Reset creative and RAW adjustments without changing the output recipe
    /// or either format's independent HDR/encoding configuration.
    func resettingAdjustments(profile:UUID?)->Self {
        var c=Controls();c.hdr=controls.hdr
        var a=AdvancedSettings.defaults
        OutputFavorite(advanced,hdrStrength:controls.hdr).restore(&a)
        a.formatFavorites=advanced.formatFavorites
        a.syncFavorites(hdrStrength:c.hdr)
        return Self(controls:c,advanced:a,profile:profile,editTouched:false,curvesTouched:false)
    }
    func resettingCrop()->Self {
        var next=self
        next.advanced.crop=nil
        return next
    }
    /// Restore HDR mapping and gain-map encoding defaults for the active
    /// format family only, without switching HDR on/off or changing edits,
    /// crop, output variant, output size or primary codec quality.
    func resettingHDR()->Self {
        var next=self
        let defaults=AdvancedSettings.defaults
        next.controls.hdr=Controls().hdr
        next.advanced.headroom=defaults.headroom
        next.advanced.sceneScale=defaults.sceneScale
        next.advanced.threshold=defaults.threshold
        next.advanced.transition=defaults.transition
        next.advanced.mapScale=defaults.mapScale
        next.advanced.mapQuality=defaults.mapQuality
        next.advanced.mapGamma=defaults.mapGamma
        next.advanced.multiChannel=defaults.multiChannel
        next.advanced.encoderPreset=defaults.encoderPreset
        next.advanced.displayNits=defaults.displayNits
        next.advanced.minContentBoost=defaults.minContentBoost
        next.advanced.maxContentBoost=defaults.maxContentBoost
        next.advanced.syncFavorites(hdrStrength:next.controls.hdr)
        return next
    }
    /// Already-developed sources start neutral, preserving compression and
    /// resolution settings rather than applying the previous RAW look.
    var compressionDefaults:Self {
        var config=AdvancedSettings.defaults
        OutputFavorite(advanced,hdrStrength:controls.hdr).restore(&config)
        config.formatFavorites=advanced.formatFavorites
        config.outputFormat=advanced.outputFamily=="AVIF" ? "avif_sdr":"jpeg_sdr"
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
        var referencePaneEnabled:Bool?=nil
        var captureDate:Date?=nil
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

// Legacy v1 clipboard envelope; retained for pasting older shared JSON.
struct SharedPhotoSettings:Decodable {
    let editor_settings:UnsavedSettings
}


// v2 plain-text clipboard: a sparse, reversible diff from neutral Studio
// defaults. Native clipboard data remains the complete original snapshot.
// Keep these v2 defaults stable if new application defaults are introduced.
struct AutoExposureCalibration:Codable,Equatable {
    var target=0.0325
    var highlightCeiling=1.2
    var valid:Bool {target.isFinite && highlightCeiling.isFinite && (0.005...0.25).contains(target) && (0.8...1.5).contains(highlightCeiling)}
}

enum CompactPhotoSettings {
    private static func object<T:Encodable>(_ value:T)throws->[String:Any] {
        guard let result=try JSONSerialization.jsonObject(with:JSONEncoder().encode(value)) as? [String:Any] else {
            throw CocoaError(.coderInvalidValue)
        }
        return result
    }
    private static func defaults()throws->[String:Any] {
        try object(UnsavedSettings(controls:Controls(),advanced:.defaults,editTouched:false,curvesTouched:false))
    }
    private static func diff(_ value:[String:Any],from base:[String:Any])->[String:Any] {
        var result:[String:Any]=[:]
        for key in Set(value.keys).union(base.keys) {
            guard let v=value[key] else {result[key]=NSNull();continue}
            guard let d=base[key] else {result[key]=v;continue}
            if let v=v as? [String:Any],let d=d as? [String:Any] {
                let nested=diff(v,from:d)
                if !nested.isEmpty {result[key]=nested}
            }else if !(v as? NSObject ?? NSNull()).isEqual(d) {result[key]=v}
        }
        return result
    }
    private static func merge(_ changes:[String:Any],into base:[String:Any])->[String:Any] {
        var result=base
        for (key,value) in changes {
            if let value=value as? [String:Any],let prior=base[key] as? [String:Any] {
                result[key]=merge(value,into:prior)
            }else {result[key]=value}
        }
        return result
    }
    static func encode(_ snapshot:UnsavedSettings,calibration:AutoExposureCalibration=AutoExposureCalibration())throws->Data {
        let normalized=UnsavedSettings(controls:snapshot.controls,advanced:snapshot.advanced,editTouched:snapshot.editTouched,curvesTouched:snapshot.curvesTouched)
        var current=try object(normalized),base=try defaults()
        // The selected codec's favorite duplicates the top-level values;
        // only the inactive codec's independent changes need to be shared.
        let family=normalized.advanced.outputFamily
        for isCurrent in [true,false] {
            var entry=isCurrent ? current:base
            if var advanced=entry["advanced"] as? [String:Any],
               var favorites=advanced["formatFavorites"] as? [String:Any] {
                favorites.removeValue(forKey:family)
                advanced["formatFavorites"]=favorites
                entry["advanced"]=advanced
            }
            if isCurrent {current=entry}else{base=entry}
        }
        // The touched indicators are normally derivable from the settings.
        // Preserve unusual historical flags only when they differ.
        let inferredEdit=normalized.advanced.hasEditAdjustments(normalized.controls)
        let inferredCurves = !normalized.advanced.curvesMatch(.defaults)
        for (key,inferred) in [("editTouched",inferredEdit),("curvesTouched",inferredCurves)] {
            base[key]=inferred
        }
        var compact=diff(current,from:base)
        let calibrationDiff=diff(try object(calibration),from:try object(AutoExposureCalibration()))
        if !calibrationDiff.isEmpty {compact["auto_exposure"]=calibrationDiff}
        compact["photo_settings_version"]=2
        return try JSONSerialization.data(withJSONObject:compact,options:[.prettyPrinted,.sortedKeys])
    }
    private static func changes(_ data:Data)throws->[String:Any] {
        guard var changes=try JSONSerialization.jsonObject(with:data) as? [String:Any],
              changes.removeValue(forKey:"photo_settings_version") as? Int==2,
              Set(changes.keys).isSubset(of:["controls","advanced","editTouched","curvesTouched","auto_exposure"]) else {
            throw CocoaError(.coderInvalidValue)
        }
        return changes
    }
    static func calibration(_ data:Data,onto base:AutoExposureCalibration=AutoExposureCalibration())throws->AutoExposureCalibration {
        let changes=try changes(data)
        guard let raw=changes["auto_exposure"] else{return base}
        guard let patch=raw as? [String:Any],Set(patch.keys).isSubset(of:["target","highlightCeiling"]) else{throw CocoaError(.coderInvalidValue)}
        let decoded=try JSONDecoder().decode(AutoExposureCalibration.self,from:JSONSerialization.data(withJSONObject:merge(patch,into:try object(base))))
        guard decoded.valid else{throw CocoaError(.coderInvalidValue)}
        return decoded
    }
    static func decode(_ data:Data,onto destination:UnsavedSettings?=nil)throws->UnsavedSettings {
        var changes=try changes(data)
        // Reject invalid calibration even when only the photo snapshot is read.
        _=try calibration(data)
        changes.removeValue(forKey:"auto_exposure")
        let base=try destination.map{try object($0)} ?? defaults()
        let expanded=merge(changes,into:base)
        var snapshot=try JSONDecoder().decode(UnsavedSettings.self,from:JSONSerialization.data(withJSONObject:expanded))
        snapshot.advanced.syncFavorites(hdrStrength:snapshot.controls.hdr)
        if changes["editTouched"]==nil {
            snapshot.editTouched=snapshot.advanced.hasEditAdjustments(snapshot.controls)
        }
        if changes["curvesTouched"]==nil {snapshot.curvesTouched = !snapshot.advanced.curvesMatch(.defaults)}
        return snapshot
    }
}


// One AppKit item advertises both representations atomically. Sequential
// writes to the general pasteboard can lose the other representation.
enum PhotoSettingsClipboard {
    static let nativeType=NSPasteboard.PasteboardType("com.ssphoto.lab.settings-json")
    @discardableResult static func write(_ snapshot:UnsavedSettings,calibration:AutoExposureCalibration,to board:NSPasteboard)->Bool {
        guard let native=try? JSONEncoder().encode(snapshot),
              let compact=try? CompactPhotoSettings.encode(snapshot,calibration:calibration),
              let text=String(data:compact,encoding:.utf8) else{return false}
        let item=NSPasteboardItem()
        guard item.setData(native,forType:nativeType),item.setString(text,forType:.string) else{return false}
        board.clearContents()
        return board.writeObjects([item])
    }
    static func read(from board:NSPasteboard)->UnsavedSettings? {
        let decoder=JSONDecoder()
        if let data=board.data(forType:nativeType),let snapshot=try? decoder.decode(UnsavedSettings.self,from:data){return snapshot}
        guard let text=board.string(forType:.string),let data=text.data(using:.utf8) else{return nil}
        return (try? CompactPhotoSettings.decode(data))
            ?? (try? decoder.decode(SharedPhotoSettings.self,from:data))?.editor_settings
            ?? (try? decoder.decode(UnsavedSettings.self,from:data))
    }
}

/// A folder default is a reusable editor snapshot, not an export association.
/// Compact copy/paste JSON and existing full sidecars are also accepted.
enum FolderPhotoDefaults {
    static func url(for source:URL)->URL {
        source.deletingLastPathComponent().appendingPathComponent(".sss",isDirectory:true).appendingPathComponent("default.sss.json")
    }
    /// Invert the native compiled RAW recipe into editable values. A recorded
    /// per-photo meter result freezes the actual EV used by adaptive CLI export.
    static func recipeSnapshot(_ p:[String:Any],meter:[String:Any]?=nil,requireMeter:Bool=false)throws->UnsavedSettings {
        func dict(_ key:String)->[String:Any] {p[key] as? [String:Any] ?? [:]}
        func n(_ d:[String:Any],_ key:String,_ fallback:Double)->Double {let v=(d[key] as? NSNumber)?.doubleValue ?? fallback;return v.isFinite && abs(v)<1e8 ? v:fallback}
        func b(_ d:[String:Any],_ key:String,_ fallback:Bool)->Bool {d[key] as? Bool ?? fallback}
        var a=AdvancedSettings.defaults,c=Controls()
        guard let x=p["tone_in"] as? [Double],let y=p["tone_out"] as? [Double],
              x.count==y.count,x.count>=2,let coeff=p["color_coefficients"] as? [[Double]],
              coeff.count==13,coeff.allSatisfy({$0.count==3}) else {throw CocoaError(.coderInvalidValue)}
        a.defaultToneIn=x;a.defaultToneOut=y;a.defaultCoefficients=coeff
        a.toneStrength=n(p,"tone_strength",1);a.colorStrength=n(p,"color_strength",1);a.residualLimit=n(p,"residual_limit",0.18)
        if let crop=p["crop"] as? [String:Any] {a.crop=CropSettings(dictionary:crop)}
        let l=dict("live_light"),v=dict("slider_approximation"),raw=dict("raw_options"),hue=dict("hue_adjustments"),detail=dict("detail_options"),ex=dict("export_options"),hdr=dict("hdr_options"),auto=dict("auto_exposure")
        c.exposure=n(l,"exposure",0);c.contrast=n(l,"contrast",0);c.highlights=n(l,"highlights",0);c.shadows=n(l,"shadows",0);c.warmth=n(l,"warmth",0);c.tint=n(l,"tint",0)
        c.saturation=n(v,"saturation_response",0)*0.16;c.vibrance=n(v,"vibrance_response",0)*0.26;c.hdr=n(p,"hdr_strength",1)
        a.wb=raw["wb"] as? String ?? a.wb;a.demosaic=Int(n(raw,"demosaic",Double(a.demosaic)));a.highlightMode=Int(n(raw,"highlight_mode",Double(a.highlightMode)));a.fbdd=Int(n(raw,"fbdd",Double(a.fbdd)))
        a.noise=n(raw,"noise",a.noise);a.median=n(raw,"median",a.median);a.rawEV=n(raw,"raw_ev",a.rawEV);a.rawPreserve=n(raw,"raw_preserve",a.rawPreserve);a.rawMaximum=n(raw,"raw_maximum",a.rawMaximum);a.caRed=n(raw,"ca_red",a.caRed);a.caBlue=n(raw,"ca_blue",a.caBlue);a.autoBright=b(raw,"auto_bright",a.autoBright)
        if b(auto,"creative",false) {
            if let m=meter,let ev=m["creative_ev"] as? NSNumber,ev.doubleValue.isFinite {
                c.exposure=ev.doubleValue;a.rawEV=n(m,"raw_ev",a.rawEV)
            } else if requireMeter {throw NSError(domain:"PhotoLab",code:12,userInfo:[NSLocalizedDescriptionKey:"Adaptive export is missing its recorded exposure measurement."])}
        }
        a.hueSaturation=hue["saturation"] as? [Double] ?? a.hueSaturation;a.hueLuminance=hue["luminance"] as? [Double] ?? a.hueLuminance;a.hueShift=hue["shift"] as? [Double] ?? a.hueShift
        a.sharpen=n(detail,"sharpen",a.sharpen);a.smooth=n(detail,"smooth",a.smooth)
        a.outputFormat=p["output_selection"] as? String ?? "jpeg_sdr";a.jpegQuality=n(ex,"jpeg_quality",a.jpegQuality);a.avifQuality=n(ex,"avif_quality",n(ex,"heic_quality",40));a.longEdge=Int(n(ex,"long_edge",3840));a.jpegSubsampling=Int(n(ex,"jpeg_subsampling",2));a.avifChroma=ex["avif_chroma"] as? String ?? ex["heic_chroma"] as? String ?? "420"
        a.avifBitDepth=(ex["avif_bit_depth"] as? NSNumber)?.intValue;a.avifSpeed=(ex["avif_speed"] as? NSNumber)?.intValue;a.avifLossless=ex["avif_lossless"] as? Bool;a.jpegOptimize=ex["jpeg_optimize"] as? Bool;a.jpegProgressive=ex["jpeg_progressive"] as? Bool
        a.customWidth=(ex["target_width"] as? NSNumber)?.intValue;a.customHeight=(ex["target_height"] as? NSNumber)?.intValue
        a.headroom=n(hdr,"headroom",a.headroom);a.sceneScale=n(hdr,"scene_scale",a.sceneScale);a.threshold=n(hdr,"threshold",a.threshold);a.transition=n(hdr,"transition",a.transition);a.mapScale=n(hdr,"map_scale",a.mapScale);a.mapQuality=n(hdr,"map_quality",a.mapQuality);a.mapGamma=n(hdr,"map_gamma",a.mapGamma);a.multiChannel=n(hdr,"multi_channel",0) != 0;a.encoderPreset=Int(n(hdr,"encoder_preset",Double(a.encoderPreset)));a.displayNits=n(hdr,"display_nits",a.displayNits)
        a.syncFavorites(hdrStrength:c.hdr)
        return UnsavedSettings(controls:c,advanced:a,editTouched:a.hasEditAdjustments(c),curvesTouched:!a.curvesMatch(.defaults))
    }
    static func decode(_ data:Data)throws->UnsavedSettings {
        let object=try JSONSerialization.jsonObject(with:data) as? [String:Any] ?? [:]
        var snapshot:UnsavedSettings
        if object["photo_settings_version"] as? Int==2 {
            snapshot=try CompactPhotoSettings.decode(data)
        } else if let editor=object["editor_settings"] as? [String:Any] {
            if let version=object["photo_lab_sidecar_version"] as? Int,version != 1 {
                throw CocoaError(.coderInvalidValue)
            }
            let settingsData=try JSONSerialization.data(withJSONObject:editor)
            snapshot=try JSONDecoder().decode(UnsavedSettings.self,from:settingsData)
        } else if let preset=object["pipeline_preset"] as? [String:Any] {
            snapshot=try recipeSnapshot(preset)
        } else {
            snapshot=try JSONDecoder().decode(UnsavedSettings.self,from:data)
        }
        snapshot.advanced.migrateCurves()
        snapshot.advanced.syncFavorites(hdrStrength:snapshot.controls.hdr)
        return snapshot
    }
    static func load(for source:URL)throws->UnsavedSettings? {
        let file=url(for:source)
        guard FileManager.default.fileExists(atPath:file.path) else{return nil}
        return try decode(Data(contentsOf:file))
    }
    static func state(_ snapshot:UnsavedSettings)->PhotoEditState {
        PhotoEditState(controls:snapshot.controls,advanced:snapshot.advanced,profile:UnsavedSettings.selectionID,
                       editTouched:snapshot.advanced.hasEditAdjustments(snapshot.controls),curvesTouched:!snapshot.advanced.curvesMatch(.defaults))
    }
}
