import Foundation

/// Slider bounds are a local UI preference, not part of a photo's edits.
/// Only an explicit reset collapses previously expanded bounds.
struct AdaptiveSliderRanges:Codable,Equatable {
    private struct Bounds:Codable,Equatable {
        var lower:Double
        var upper:Double
    }
    private var expanded:[String:Bounds]=[:]
    static let preferenceKey="expandedAdjustmentSliderRanges"

    static func load(_ defaults:UserDefaults = .standard)->Self {
        guard let data=defaults.data(forKey:preferenceKey),
              let saved=try? JSONDecoder().decode(Self.self,from:data) else{return Self()}
        return saved
    }
    func save(_ defaults:UserDefaults = .standard) {
        if let data=try? JSONEncoder().encode(self) {defaults.set(data,forKey:Self.preferenceKey)}
    }
    func range(for name:String,baseline:ClosedRange<Double>,current:Double?=nil)->ClosedRange<Double> {
        var lower=baseline.lowerBound,upper=baseline.upperBound
        func extend(_ requested:Double) {
            guard !baseline.contains(requested),
                  let value=SliderTypedInput.value(requested,for:name) else{return}
            lower=min(lower,value);upper=max(upper,value)
            // Keep both signs reachable, without shrinking the normal range
            // or introducing an invalid endpoint on positive-only controls.
            if let opposite=SliderTypedInput.value(-value,for:name) {
                lower=min(lower,opposite);upper=max(upper,opposite)
            }
        }
        if let bounds=expanded[name],bounds.lower<=bounds.upper {
            // Also mirror ranges saved by the earlier one-sided implementation.
            extend(bounds.lower);extend(bounds.upper)
        }
        if let current {extend(current)}
        return lower...upper
    }
    @discardableResult mutating func include(_ requested:Double,for name:String,baseline:ClosedRange<Double>)->Bool {
        guard let value=SliderTypedInput.value(requested,for:name) else{return false}
        let previous=range(for:name,baseline:baseline)
        guard !previous.contains(value) else{return false}
        let next=range(for:name,baseline:baseline,current:value)
        expanded[name]=Bounds(lower:next.lowerBound,upper:next.upperBound)
        return true
    }
    @discardableResult mutating func reset(_ name:String)->Bool {expanded.removeValue(forKey:name) != nil}
}

/// Normal slider ranges are not validation ranges. Only actual native value
/// domains, numeric representation, and pathological work counts are checked.
enum SliderTypedInput {
    static func value(_ requested:Double,for name:String)->Double? {
        guard requested.isFinite,Float(requested).isFinite else{return nil}
        var value=requested
        if ["Median filter passes","Gain map downsample","Gain map quality"].contains(name) {
            value=value.rounded()
        }
        switch name {
        case "RAW exposure":guard (-2...3).contains(value) else{return nil}
        case "Preserve highlights","Maximum adjustment","Neighbor influence":
            guard (0...1).contains(value) else{return nil}
        case "Gain map downsample":guard (1...128).contains(value) else{return nil}
        case "Gain map quality":guard (0...100).contains(value) else{return nil}
        case "Target display peak":guard (203...10000).contains(value) else{return nil}
        case "Gain map gamma","Red CA scale","Blue CA scale":guard Float(value)>0 else{return nil}
        case "Maximum headroom":guard value>=1 else{return nil}
        case "Highlight boost","RAW scene scale","Transition width","Wavelet noise threshold":
            guard value>=0 else{return nil}
        case "Median filter passes":
            // Each pass traverses the RAW. Guard against a typo requesting
            // effectively unbounded work while permitting far more than 5.
            guard (0...1000).contains(value) else{return nil}
        case "Exposure","Highlights","Shadows":
            guard Float(pow(2,value)).isFinite else{return nil}
        case "Warmth offset":
            guard Float(pow(2,abs(value)*0.45)).isFinite else{return nil}
        case "Tint offset":
            guard Float(pow(2,abs(value)*0.35)).isFinite else{return nil}
        default:break
        }
        return value
    }
    static func invalidMessage(for name:String)->String {
        switch name {
        case "RAW exposure":return "RAW exposure must be between −2 and +3 EV (LibRaw)."
        case "Preserve highlights","Maximum adjustment","Neighbor influence":return name+" must be between 0 and 1."
        case "Gain map downsample":return "Gain map downsample must be 1–128×."
        case "Gain map quality":return "Gain map quality must be 0–100."
        case "Target display peak":return "Target display peak must be 203–10,000 nits."
        case "Gain map gamma","Red CA scale","Blue CA scale":return name+" must be positive."
        case "Maximum headroom":return "Maximum headroom must be at least 1×."
        case "Highlight boost","RAW scene scale","Transition width","Wavelet noise threshold":return name+" cannot be negative."
        case "Median filter passes":return "Median filter passes must be 0–1000 to keep processing bounded."
        default:return "Enter a finite, numerically representable value for "+name+"."
        }
    }
}


/// Keep the readout compact independently of the stored adjustment precision.
enum SliderValueReadout {
    static func format(_ value:Double,multiplier:Double,wholeUnits:Bool)->String {
        let displayed=value*multiplier
        if abs(displayed)>=1_000_000 {return String(format:"%.2e",displayed)}
        var text=String(format:"%.2f",displayed)
        if text=="-0.00" {text="0.00"}
        if wholeUnits {
            while text.last=="0" && text.contains(".") {text.removeLast()}
            if text.last=="." {text.removeLast()}
        }
        return text
    }
}
