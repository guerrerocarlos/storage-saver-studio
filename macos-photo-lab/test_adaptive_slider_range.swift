import Foundation

@main struct AdaptiveSliderRangeTests {
    static func main() {
        let normal = -2.0...2.0
        var ranges=AdaptiveSliderRanges()
        precondition(ranges.range(for:"Exposure",baseline:normal)==normal)
        precondition(ranges.include(4.25,for:"Exposure",baseline:normal))
        precondition(ranges.range(for:"Exposure",baseline:normal)==(-4.25...4.25))
        precondition(ranges.include(-6.5,for:"Exposure",baseline:normal))
        precondition(ranges.range(for:"Exposure",baseline:normal)==(-6.5...6.5))
        precondition(!ranges.include(1,for:"Exposure",baseline:normal))
        precondition(ranges.range(for:"Exposure",baseline:normal,current:0)==(-6.5...6.5))
        precondition(ranges.range(for:"Contrast",baseline:normal)==normal)
        precondition(ranges.include(7,for:"Contrast",baseline:normal))
        precondition(ranges.range(for:"Exposure",baseline:normal,current:9)==(-9...9))
        precondition(!ranges.include(.infinity,for:"Exposure",baseline:normal))
        precondition(!ranges.include(.nan,for:"Exposure",baseline:normal))
        precondition(!ranges.include(Double.greatestFiniteMagnitude,for:"Exposure",baseline:normal))
        let suite="sss.slider-range.test."+UUID().uuidString
        let defaults=UserDefaults(suiteName:suite)!
        defer {defaults.removePersistentDomain(forName:suite)}
        ranges.save(defaults)
        var restored=AdaptiveSliderRanges.load(defaults)
        precondition(restored==ranges)
        precondition(restored.reset("Exposure"))
        precondition(restored.range(for:"Exposure",baseline:normal)==normal)
        precondition(restored.range(for:"Contrast",baseline:normal)==(-7...7))
        precondition(!restored.reset("Exposure"))
        restored.save(defaults)
        precondition(AdaptiveSliderRanges.load(defaults)==restored)
        print("Independent symmetric range expansion, retention, persistence and reset verified")

        // Negative-first expansion and asymmetric normal ranges.
        var asymmetric=AdaptiveSliderRanges()
        let saturation=0.0...0.8
        precondition(asymmetric.range(for:"Saturation",baseline:saturation)==saturation)
        precondition(!asymmetric.include(0.5,for:"Saturation",baseline:saturation))
        precondition(asymmetric.include(-1.25,for:"Saturation",baseline:saturation))
        precondition(asymmetric.range(for:"Saturation",baseline:saturation)==(-1.25...1.25))
        precondition(asymmetric.include(2.5,for:"Saturation",baseline:saturation))
        precondition(asymmetric.range(for:"Saturation",baseline:saturation)==(-2.5...2.5))
        precondition(!asymmetric.include(-2.5,for:"Saturation",baseline:saturation))
        precondition(asymmetric.reset("Saturation"))
        precondition(asymmetric.range(for:"Saturation",baseline:saturation)==saturation)
        precondition(asymmetric.include(-0.2,for:"Saturation",baseline:saturation))
        precondition(asymmetric.range(for:"Saturation",baseline:saturation)==(-0.2...0.8))

        // Native domains never gain invalid mirrored endpoints.
        precondition(asymmetric.include(20,for:"Gain map gamma",baseline:0.01...10))
        precondition(asymmetric.range(for:"Gain map gamma",baseline:0.01...10)==(0.01...20))
        precondition(asymmetric.include(16,for:"Maximum headroom",baseline:1.1...8))
        precondition(asymmetric.range(for:"Maximum headroom",baseline:1.1...8)==(1.1...16))
        precondition(!asymmetric.include(-20,for:"Gain map gamma",baseline:0.01...10))
        precondition(!asymmetric.include(4,for:"RAW exposure",baseline:-2...3))
        precondition(asymmetric.include(-200,for:"Exposure",baseline:normal))
        precondition(asymmetric.range(for:"Exposure",baseline:normal)==(-200...2))
        // Upgrade previously persisted one-sided bounds without losing either end.
        let legacy=Data(#"{"expanded":{"Exposure":{"lower":-2,"upper":8},"Saturation":{"lower":-3,"upper":0.8},"Gain map gamma":{"lower":0.01,"upper":20}}}"#.utf8)
        defaults.set(legacy,forKey:AdaptiveSliderRanges.preferenceKey)
        let upgraded=AdaptiveSliderRanges.load(defaults)
        precondition(upgraded.range(for:"Exposure",baseline:normal)==(-8...8))
        precondition(upgraded.range(for:"Saturation",baseline:saturation)==(-3...3))
        precondition(upgraded.range(for:"Gain map gamma",baseline:0.01...10)==(0.01...20))
        print("Negative-first, asymmetric defaults, native limits and legacy range migration verified")

        for (name,request) in [("Exposure",4.25),("Exposure",-6.5),("Contrast",1.5),
                               ("Saturation",-1.5),("Vibrance",3),("Hue rotation",720),
                               ("Hue luminance",0.75),("Sharpen",4),("Smoothing",2),
                               ("Gain map gamma",0.0001),("Red CA scale",1.1),
                               ("Maximum headroom",16),("Wavelet noise threshold",2500)] {
            precondition(SliderTypedInput.value(request,for:name)==request,name)
        }
        precondition(SliderTypedInput.value(8.2,for:"Median filter passes")==8)
        for (name,request) in [("RAW exposure",4.0),("Preserve highlights",1.5),
                               ("Maximum adjustment",-0.1),("Neighbor influence",2),
                               ("Gain map downsample",129),("Gain map quality",101),
                               ("Target display peak",12000),("Gain map gamma",0),
                               ("Maximum headroom",0.5),("Blue CA scale",-1),
                               ("Median filter passes",1e10),("Exposure",1000),
                               ("Exposure",Double.infinity),("Contrast",Double.nan)] {
            precondition(SliderTypedInput.value(request,for:name)==nil,name)
        }
        print("Expanded creative values and actual native-domain validation verified")

        let precise=4.123456789
        precondition(SliderValueReadout.format(precise,multiplier:1,wholeUnits:false)=="4.12")
        precondition(SliderValueReadout.format(-precise,multiplier:1,wholeUnits:false)=="-4.12")
        precondition(SliderValueReadout.format(0.123456789,multiplier:100,wholeUnits:true)=="12.35")
        precondition(SliderValueReadout.format(0.25,multiplier:100,wholeUnits:true)=="25")
        precondition(SliderValueReadout.format(0.125,multiplier:100,wholeUnits:true)=="12.5")
        precondition(SliderValueReadout.format(0.0001,multiplier:1,wholeUnits:false)=="0.00")
        precondition(SliderValueReadout.format(-0.0001,multiplier:1,wholeUnits:false)=="0.00")
        precondition(SliderValueReadout.format(12345678.9,multiplier:1,wholeUnits:false)=="1.23e+07")
        precondition(SliderTypedInput.value(precise,for:"Exposure")==precise)
        print("Two-decimal readouts, scaled units, large values and unchanged typed precision verified")
    }
}
