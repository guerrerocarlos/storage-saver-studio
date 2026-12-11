import Foundation

@main struct AdaptiveSliderRangeTests {
    static func main() {
        let normal = -2.0...2.0
        var ranges=AdaptiveSliderRanges()
        precondition(ranges.range(for:"Exposure",baseline:normal)==normal)
        precondition(ranges.include(4.25,for:"Exposure",baseline:normal))
        precondition(ranges.range(for:"Exposure",baseline:normal)==(-2...4.25))
        precondition(ranges.include(-6.5,for:"Exposure",baseline:normal))
        precondition(ranges.range(for:"Exposure",baseline:normal)==(-6.5...4.25))
        precondition(!ranges.include(1,for:"Exposure",baseline:normal))
        precondition(ranges.range(for:"Exposure",baseline:normal,current:0)==(-6.5...4.25))
        precondition(ranges.range(for:"Contrast",baseline:normal)==normal)
        precondition(ranges.include(7,for:"Contrast",baseline:normal))
        precondition(ranges.range(for:"Exposure",baseline:normal,current:9)==(-6.5...9))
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
        precondition(restored.range(for:"Contrast",baseline:normal)==(-2...7))
        precondition(!restored.reset("Exposure"))
        restored.save(defaults)
        precondition(AdaptiveSliderRanges.load(defaults)==restored)
        print("Independent slider range expansion, retention, persistence and reset verified")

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
