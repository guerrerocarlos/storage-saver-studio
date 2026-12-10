import Foundation

enum SettingsFolderNaming {
    static let suffix="photolab"
    static func withExtension(_ folder:URL)->URL {
        folder.pathExtension.lowercased()==suffix ? folder:folder.appendingPathExtension(suffix)
    }
    static func displayName(_ folder:URL)->String {
        let normalized=withExtension(folder)
        return normalized.deletingPathExtension().lastPathComponent.trimmingCharacters(in:.whitespacesAndNewlines)
    }
}

struct Controls: Equatable, Codable {
    var saturation = 0.0, vibrance = 0.0, exposure = 0.0, contrast = 0.0
    var highlights = 0.0, shadows = 0.0, warmth = 0.0, tint = 0.0, hdr = 1.0
    static var learned:Controls {
        var c=Controls();c.saturation=0.048;c.vibrance=0.208;return c
    }
    func editMatches(_ other:Controls)->Bool {
        var a=self,b=other;a.hdr=1;b.hdr=1;return a==b
    }
    var dictionary: [String: Double] {
        ["saturation": saturation, "vibrance": vibrance, "exposure": exposure,
         "contrast": contrast, "highlights": highlights, "shadows": shadows,
         "warmth": warmth, "tint": tint, "hdr": hdr]
    }
}

/// A slider's transient value is applied to a private render snapshot, not
/// to the observable editor model. Typed key paths also capture hue sectors.
enum SliderDraftField:Equatable {
    case controls(WritableKeyPath<Controls,Double>)
    case advanced(WritableKeyPath<AdvancedSettings,Double>)
    func apply(_ value:Double,controls:inout Controls,advanced:inout AdvancedSettings) {
        switch self {
        case .controls(let key):controls[keyPath:key]=value
        case .advanced(let key):advanced[keyPath:key]=value
        }
    }
}
struct SliderDraft:Equatable {
    var controls:Controls
    var advanced:AdvancedSettings
    let field:SliderDraftField
    private(set) var value:Double
    init(controls:Controls,advanced:AdvancedSettings,field:SliderDraftField,value:Double) {
        self.controls=controls;self.advanced=advanced;self.field=field;self.value=value
        update(value)
    }
    mutating func update(_ value:Double) {
        self.value=value
        field.apply(value,controls:&controls,advanced:&advanced)
    }
}

struct OutputFavorite:Codable,Equatable {
    var format:String
    var longEdge:Int,customWidth:Int?,customHeight:Int?
    var jpegQuality:Double,heicQuality:Double,jpegSubsampling:Int,heicChroma:String
    var heicBitDepth:Int?=nil
    var heicPreset:String?=nil,heicTune:String?=nil
    var heicTU:Int?=nil,heicComplexity:Int?=nil
    var heicLossless:Bool?=nil,jpegOptimize:Bool?=nil,jpegProgressive:Bool?=nil
    var minContentBoost:Double?=nil,maxContentBoost:Double?=nil
    var mapScale:Double,mapQuality:Double,mapGamma:Double,multiChannel:Bool,encoderPreset:Int,displayNits:Double
    var headroom:Double?=nil,sceneScale:Double?=nil,threshold:Double?=nil,transition:Double?=nil,hdrStrength:Double?=nil
    var family:String {format.hasPrefix("heic") ? "HEIC":"JPEG"}
    init(_ a:AdvancedSettings,format:String?=nil,hdrStrength:Double?=nil) {
        self.format=format ?? a.outputSelection
        longEdge=a.longEdge;customWidth=a.customWidth;customHeight=a.customHeight
        jpegQuality=a.jpegQuality;heicQuality=a.heicQuality;jpegSubsampling=a.jpegSubsampling;heicChroma=a.heicChroma;heicBitDepth=a.heicBitDepth
        heicPreset=a.heicPreset;heicTune=a.heicTune;heicTU=a.heicTU;heicComplexity=a.heicComplexity;heicLossless=a.heicLossless;jpegOptimize=a.jpegOptimize;jpegProgressive=a.jpegProgressive;minContentBoost=a.minContentBoost;maxContentBoost=a.maxContentBoost
        mapScale=a.mapScale;mapQuality=a.mapQuality;mapGamma=a.mapGamma;multiChannel=a.multiChannel;encoderPreset=a.encoderPreset;displayNits=a.displayNits
        headroom=a.headroom;sceneScale=a.sceneScale;threshold=a.threshold;transition=a.transition;self.hdrStrength=hdrStrength
    }
    func restore(_ a:inout AdvancedSettings) {
        a.outputFormat=format;a.longEdge=longEdge;a.customWidth=customWidth;a.customHeight=customHeight
        a.jpegQuality=jpegQuality;a.heicQuality=heicQuality;a.jpegSubsampling=jpegSubsampling;a.heicChroma=heicChroma;a.heicBitDepth=heicBitDepth
        a.heicPreset=heicPreset;a.heicTune=heicTune;a.heicTU=heicTU;a.heicComplexity=heicComplexity;a.heicLossless=heicLossless;a.jpegOptimize=jpegOptimize;a.jpegProgressive=jpegProgressive;a.minContentBoost=minContentBoost;a.maxContentBoost=maxContentBoost
        a.mapScale=mapScale;a.mapQuality=mapQuality;a.mapGamma=mapGamma;a.multiChannel=multiChannel;a.encoderPreset=encoderPreset;a.displayNits=displayNits
        a.headroom=headroom ?? a.headroom;a.sceneScale=sceneScale ?? a.sceneScale;a.threshold=threshold ?? a.threshold;a.transition=transition ?? a.transition
    }
}

enum HEICFormatChoice:String,CaseIterable {
    case sdr8="8-bit SDR"
    case sdr10="10-bit SDR"
    case adaptive="Adaptive HDR"
    case pq="10-bit PQ HDR"
}

struct AdvancedSettings: Codable, Equatable {
    var toneStrength=1.0, colorStrength=1.0, residualLimit=0.18
    var toneIn: [Double]? = nil, toneOut: [Double]? = nil, coefficients: [[Double]]? = nil
    // Optional fields decode older saved Advanced settings without losing them.
    var baselineProfile: String? = nil
    var defaultToneIn: [Double]? = nil, defaultToneOut: [Double]? = nil, defaultCoefficients: [[Double]]? = nil
    var toneBezier:[[Double]]?=nil,defaultToneBezier:[[Double]]?=nil
    var activeBezier:[[Double]]? {isDefault ? defaultToneBezier:toneBezier}
    var isDefault:Bool { baselineProfile=="default" }
    var activeProfile:String {isDefault ? "default":"learned"}
    var activeToneIn:[Double]? {isDefault ? defaultToneIn:toneIn}
    var activeToneOut:[Double]? {isDefault ? defaultToneOut:toneOut}
    var activeCoefficients:[[Double]]? {isDefault ? defaultCoefficients:coefficients}
    var wb="camera", demosaic = -1, highlightMode=2, fbdd=0
    var noise=0.0, median=0.0, rawEV=0.0, rawPreserve=0.0, rawMaximum=0.75
    var caRed=1.0, caBlue=1.0, autoBright=false
    var hueSaturation=[Double](repeating:0,count:12), hueLuminance=[Double](repeating:0,count:12), hueShift=[Double](repeating:0,count:12)
    var sharpen=0.0, smooth=0.0
    var headroom=4.0, sceneScale=4.0, threshold=0.65, transition=0.35
    var mapScale=4.0, mapQuality=85.0, mapGamma=1.0, multiChannel=false, encoderPreset=1, displayNits=812.0
    var jpegQuality=40.0, heicQuality=40.0, longEdge=3840, jpegSubsampling=2, heicChroma="420"
    var heicBitDepth:Int?=nil
    var heicPreset:String?=nil,heicTune:String?=nil
    var heicTU:Int?=nil,heicComplexity:Int?=nil
    var heicLossless:Bool?=nil,jpegOptimize:Bool?=nil,jpegProgressive:Bool?=nil
    var minContentBoost:Double?=nil,maxContentBoost:Double?=nil
    var customWidth:Int?=nil,customHeight:Int?=nil
    var neighborInfluence:Double?=nil
    var crop:CropSettings?=nil
    var cropSelection:CropSettings {(crop ?? .identity).sanitized}
    var outputFormat:String?=nil
    var outputSlot:Int?=nil
    var outputFavorites:[OutputFavorite]?=nil // legacy A/B data, migrated by family
    var formatFavorites:[String:OutputFavorite]?=nil
    var outputSelection:String {outputFormat ?? "jpeg_hdr"}
    var outputFamily:String {outputSelection.hasPrefix("heic") ? "HEIC":"JPEG"}
    var outputIsHDR:Bool {outputSelection != "jpeg_sdr" && outputSelection != "heic_sdr"}
    // HDR depth is dictated by the actual Apple encoder variant, not an
    // independent bit-depth setting. SDR depth is independently selectable.
    var heicFormatChoice:HEICFormatChoice {
        get {
            switch outputSelection {
            case "heic_sdr":return heicBitDepth==8 ? .sdr8:.sdr10
            case "heic_pq":return .pq
            default:return .adaptive
            }
        }
        set {
            switch newValue {
            case .sdr8:outputFormat="heic_sdr";heicBitDepth=8
            case .sdr10:outputFormat="heic_sdr";heicBitDepth=10
            case .adaptive:outputFormat="heic_adaptive"
            case .pq:outputFormat="heic_pq"
            }
        }
    }
    mutating func syncFavorites(hdrStrength:Double?=nil) {
        var formats=formatFavorites ?? [:]
        if formats.isEmpty {
            for entry in outputFavorites ?? [] {formats[entry.family]=entry}
        }
        let active=outputFamily
        let strength=hdrStrength ?? formats[active]?.hdrStrength
        formats[active]=OutputFavorite(self,hdrStrength:strength)
        // Legacy favorites did not include HDR mapping or highlight strength.
        // Seed missing values once so future format switches remain independent.
        for key in Array(formats.keys) {
            guard var entry=formats[key] else{continue}
            entry.headroom=entry.headroom ?? headroom
            entry.sceneScale=entry.sceneScale ?? sceneScale
            entry.threshold=entry.threshold ?? threshold
            entry.transition=entry.transition ?? transition
            entry.hdrStrength=entry.hdrStrength ?? strength ?? 1
            formats[key]=entry
        }
        if formats["JPEG"]==nil {formats["JPEG"]=OutputFavorite(self,format:"jpeg_hdr",hdrStrength:strength ?? 1)}
        if formats["HEIC"]==nil {formats["HEIC"]=OutputFavorite(self,format:"heic_adaptive",hdrStrength:strength ?? 1)}
        formatFavorites=formats
        outputFavorites=nil;outputSlot=nil
    }
    mutating func switchFamily(_ family:String,hdrStrength:Double)->Double {
        syncFavorites(hdrStrength:hdrStrength)
        guard let favorite=formatFavorites?[family] else{return hdrStrength}
        favorite.restore(&self)
        let strength=favorite.hdrStrength ?? hdrStrength
        syncFavorites(hdrStrength:strength)
        return strength
    }
    static var defaults:AdvancedSettings {
        var a=AdvancedSettings();a.baselineProfile="default";a.neighborInfluence=0;a.outputFormat="jpeg_hdr";a.syncFavorites(hdrStrength:1);return a
    }
    mutating func migrateCurves() {
        if let x=toneIn,let y=toneOut,let b=toneBezier,b.count==x.count-1,x.count==y.count,x.count>=2 {
            let (nx,ny)=BezierCurve(x:x,y:y,handles:b).baked()
            toneIn=nx;toneOut=ny
        }
        if let x=defaultToneIn,let y=defaultToneOut,let b=defaultToneBezier,b.count==x.count-1,x.count==y.count,x.count>=2 {
            let (nx,ny)=BezierCurve(x:x,y:y,handles:b).baked()
            defaultToneIn=nx;defaultToneOut=ny
        }
        toneBezier=nil;defaultToneBezier=nil
    }
    func curvesMatch(_ other:AdvancedSettings)->Bool {
        activeProfile==other.activeProfile && activeToneIn==other.activeToneIn && activeToneOut==other.activeToneOut &&
        activeCoefficients==other.activeCoefficients && activeBezier==other.activeBezier &&
        (neighborInfluence ?? 0)==(other.neighborInfluence ?? 0)
    }
    func editMatches(_ o:AdvancedSettings)->Bool {
        toneStrength==o.toneStrength && colorStrength==o.colorStrength && residualLimit==o.residualLimit &&
        wb==o.wb && demosaic==o.demosaic && highlightMode==o.highlightMode && fbdd==o.fbdd &&
        noise==o.noise && median==o.median && rawEV==o.rawEV && rawPreserve==o.rawPreserve &&
        rawMaximum==o.rawMaximum && caRed==o.caRed && caBlue==o.caBlue && autoBright==o.autoBright &&
        hueSaturation==o.hueSaturation && hueLuminance==o.hueLuminance && hueShift==o.hueShift &&
        sharpen==o.sharpen && smooth==o.smooth && cropSelection==o.cropSelection
    }
    /// The Edit indicator describes actual adjustments, not whether a preset
    /// was modified after selection. HDR and curve changes have separate dots.
    func hasEditAdjustments(_ controls:Controls)->Bool {
        !controls.editMatches(Controls()) || !editMatches(.defaults)
    }
    /// Comparisons of rendered outputs ignore inactive format presets.
    var renderIdentity:AdvancedSettings {
        var a=self;a.formatFavorites=nil;a.outputFavorites=nil;a.outputSlot=nil;a.neighborInfluence=nil
        a.crop=cropSelection.isIdentity ? nil:cropSelection
        return a
    }
    var dictionary:[String:Any] {
        var d:[String:Any]=[
            "output_selection":outputSelection,"baseline_profile":activeProfile,"tone_strength":toneStrength,"color_strength":colorStrength,"residual_limit":residualLimit,
            "raw_options":["wb":wb,"demosaic":demosaic,"highlight_mode":highlightMode,"fbdd":fbdd,"noise":noise,"median":Int(median.rounded()),"raw_ev":rawEV,"raw_preserve":rawPreserve,"raw_maximum":rawMaximum,"ca_red":caRed,"ca_blue":caBlue,"auto_bright":autoBright],
            "hdr_options":["headroom":headroom,"scene_scale":sceneScale,"threshold":threshold,"transition":transition,"map_scale":Int(mapScale.rounded()),"map_quality":Int(mapQuality.rounded()),"map_gamma":mapGamma,"multi_channel":multiChannel ? 1:0,"encoder_preset":encoderPreset,"display_nits":displayNits],
            "hue_adjustments":["saturation":hueSaturation,"luminance":hueLuminance,"shift":hueShift],
            "detail_options":["sharpen":sharpen,"smooth":smooth],
            "export_options":["jpeg_quality":Int(jpegQuality.rounded()),"heic_quality":Int(heicQuality.rounded()),"long_edge":longEdge,"jpeg_subsampling":jpegSubsampling,"heic_chroma":heicChroma,"heic_bit_depth":heicBitDepth ?? 10,"heic_preset":heicPreset ?? "fast","heic_tune":heicTune ?? "ssim","heic_lossless":heicLossless ?? false,"jpeg_optimize":jpegOptimize ?? true,"jpeg_progressive":jpegProgressive ?? false]]
        var encoding=d["export_options"] as! [String:Any]
        if let v=heicTU {encoding["heic_tu_depth"]=v}
        if let v=heicComplexity {encoding["heic_complexity"]=v}
        d["export_options"]=encoding
        var hdr=d["hdr_options"] as! [String:Any]
        if let v=minContentBoost {hdr["min_content_boost"]=v}
        if let v=maxContentBoost {hdr["max_content_boost"]=v}
        d["hdr_options"]=hdr
        if !cropSelection.isIdentity {d["crop"]=cropSelection.dictionary}
        if let x=activeToneIn,let y=activeToneOut { d["tone_in"]=x;d["tone_out"]=y }
        if let c=activeCoefficients { d["coefficients"]=c }
        if let b=activeBezier {d["tone_bezier"]=b}
        if let w=customWidth,let h=customHeight {
            var ex=d["export_options"] as! [String:Any]
            ex["target_width"]=w;ex["target_height"]=h;d["export_options"]=ex
        }
        return d
    }
}


// Multi-photo editing copies only changed controls, preserving unrelated
// adjustments on each destination photo. A full paste is handled separately.
private func copyChanged<Root,Value:Equatable>(_ paths:[WritableKeyPath<Root,Value>],from before:Root,to after:Root,into target:inout Root) {
    for path in paths where before[keyPath:path] != after[keyPath:path] {
        target[keyPath:path]=after[keyPath:path]
    }
}
extension Controls {
    mutating func applyChanges(from before:Controls,to after:Controls) {
        copyChanged([\.saturation,\.vibrance,\.exposure,\.contrast,\.highlights,\.shadows,\.warmth,\.tint,\.hdr],from:before,to:after,into:&self)
    }
}
extension AdvancedSettings {
    mutating func applyChanges(from before:AdvancedSettings,to after:AdvancedSettings,hdrStrength:Double) {
        copyChanged([\.toneStrength,\.colorStrength,\.residualLimit,\.noise,\.median,\.rawEV,\.rawPreserve,\.rawMaximum,\.caRed,\.caBlue,\.sharpen,\.smooth],from:before,to:after,into:&self)
        copyChanged([\.wb],from:before,to:after,into:&self)
        copyChanged([\.demosaic,\.highlightMode,\.fbdd],from:before,to:after,into:&self)
        copyChanged([\.autoBright],from:before,to:after,into:&self)
        // Each hue slider changes one sector at a time, not the whole array.
        for path in [\AdvancedSettings.hueSaturation,\.hueLuminance,\.hueShift] {
            let old=before[keyPath:path],new=after[keyPath:path]
            if old != new {
                if old.count==new.count && self[keyPath:path].count==new.count {
                    for i in new.indices where old[i] != new[i] {self[keyPath:path][i]=new[i]}
                } else {self[keyPath:path]=new}
            }
        }
        // Curve changes apply the same active curve/matrix, not a mix of
        // coefficients from unrelated baselines.
        if before.activeProfile != after.activeProfile || before.activeToneIn != after.activeToneIn ||
            before.activeToneOut != after.activeToneOut || before.activeCoefficients != after.activeCoefficients ||
            before.activeBezier != after.activeBezier {
            baselineProfile=after.baselineProfile
            if after.isDefault {
                defaultToneIn=after.defaultToneIn;defaultToneOut=after.defaultToneOut
                defaultCoefficients=after.defaultCoefficients;defaultToneBezier=after.defaultToneBezier
            } else {
                toneIn=after.toneIn;toneOut=after.toneOut;coefficients=after.coefficients;toneBezier=after.toneBezier
            }
        }
        copyChanged([\.neighborInfluence],from:before,to:after,into:&self)
        if before.cropSelection != after.cropSelection {crop=after.cropSelection.isIdentity ? nil:after.cropSelection}
        if before.outputFamily != after.outputFamily || (before.outputSelection != after.outputSelection && outputFamily != after.outputFamily) {
            syncFavorites(hdrStrength:hdrStrength)
            OutputFavorite(after).restore(&self)
        } else {
            copyChanged([\.headroom,\.sceneScale,\.threshold,\.transition,\.mapScale,\.mapQuality,\.mapGamma,\.displayNits,\.jpegQuality,\.heicQuality],from:before,to:after,into:&self)
            copyChanged([\.longEdge,\.jpegSubsampling,\.encoderPreset],from:before,to:after,into:&self)
            copyChanged([\.heicChroma],from:before,to:after,into:&self)
            copyChanged([\.customWidth,\.customHeight,\.heicBitDepth,\.heicTU,\.heicComplexity],from:before,to:after,into:&self)
            copyChanged([\.heicPreset,\.heicTune,\.outputFormat],from:before,to:after,into:&self)
            copyChanged([\.heicLossless,\.jpegOptimize,\.jpegProgressive],from:before,to:after,into:&self)
            copyChanged([\.minContentBoost,\.maxContentBoost],from:before,to:after,into:&self)
            copyChanged([\.multiChannel],from:before,to:after,into:&self)
        }
    }
}
