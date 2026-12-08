import Foundation
import CoreImage
import ImageIO

@main struct NativePipelineTests {
    private final class BackgroundResult: @unchecked Sendable {
        var value:Result<Void,Error>!
    }
    static func awaitBackground(_ work:@escaping ()throws->Void)throws {
        let group=DispatchGroup(),result=BackgroundResult();group.enter()
        DispatchQueue(label:"native-test",qos:.userInitiated).async {result.value=Result{try work()};group.leave()}
        group.wait();try result.value.get()
    }
    static func main()throws {
        let raw=try NativePixels(pl_test_image(320,240))
        let baseline=try NativePipeline.loadBaseline()
        let advanced:[String:Any]=["baseline_profile":"default","output_selection":"jpeg_hdr","export_options":["jpeg_quality":50,"heic_quality":50,"heic_bit_depth":10,"heic_chroma":"420"],"hdr_options":["scene_scale":4,"headroom":4,"threshold":0.3,"transition":0.2]]
        let preset=NativePipeline.preset(settings:["hdr":1],advanced:advanced,baseline:baseline)
        let styled=try raw.styled(preset,stage:0).styled(preset,stage:1)
        var narrow=preset
        narrow["tone_in"]=[0.0,0.09283122420310974,0.09283122520310974,1.0]
        narrow["tone_out"]=[0.0,0.05,0.1,1.0]
        _=try raw.styled(narrow,stage:0) // Saved direct curves can have sub-float-precision knot spacing.
        let brighter=NativePipeline.preset(settings:["hdr":1,"exposure":0.5],advanced:advanced,baseline:baseline)
        let edited=try raw.styled(brighter,stage:0).styled(brighter,stage:1)
        let originalPNG=try NativePipeline.neutral(styled),editedPNG=try NativePipeline.neutral(edited);precondition(originalPNG != editedPNG)
        for format in ["jpeg_sdr","jpeg_hdr","heic_sdr","heic_adaptive","heic_pq"] {
            let (bytes,actual)=try NativePipeline.encode(raw:raw,styled:styled,preset:preset,format:format,allowFallback:false)
            precondition(actual==format)
            guard let src=CGImageSourceCreateWithData(bytes as CFData,nil),
                  let props=CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [String:Any] else{fatalError("Unreadable "+format)}
            precondition((props[kCGImagePropertyPixelWidth as String] as? Int)==320)
            precondition((props[kCGImagePropertyPixelHeight as String] as? Int)==240)
            if format=="jpeg_hdr" || format=="heic_adaptive" || format=="heic_pq" {
                guard let expanded=CIImage(data:bytes,options:[.expandToHDR:true]) else{fatalError("Missing HDR")}
                precondition(expanded.contentHeadroom>1,format)
            }
            print("Native \(format): \(bytes.count) bytes, decoded 320×240")
        }
        var eight=preset;var ex=advanced["export_options"] as! [String:Any];ex["heic_bit_depth"]=8;eight["export_options"]=ex
        let (encoded,_)=try NativePipeline.encode(raw:raw,styled:styled,preset:eight,format:"heic_sdr",allowFallback:false)
        precondition(CGImageSourceCreateWithData(encoded as CFData,nil) != nil)
        let (w,h)=NativePipeline.fit(6000,4000,boxWidth:3840,boxHeight:3840);precondition(w==3840 && h==2560)
        let fm=FileManager.default,tmp=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:tmp,withIntermediateDirectories:false);defer{try? fm.removeItem(at:tmp)}
        let source=tmp.appendingPathComponent("test.CR3");try Data([1]).write(to:source)
        let first=try ExportPairWriter.publish(source:source,folder:tmp,stem:"test",ext:".jpg",image:Data([2]),overwrite:nil){_ in Data([3])}
        let second=try ExportPairWriter.publish(source:source,folder:tmp,stem:"test",ext:".jpg",image:Data([4]),overwrite:nil){_ in Data([5])}
        precondition(first.0 != second.0 && first.1 != second.1)
        _=try ExportPairWriter.publish(source:source,folder:tmp,stem:"test",ext:".jpg",image:Data([6]),overwrite:["file":first.0.lastPathComponent,"sidecar":first.1.lastPathComponent]){_ in Data([7])}
        let firstBytes=try Data(contentsOf:first.0),secondBytes=try Data(contentsOf:second.0),sourceBytes=try Data(contentsOf:source)
        precondition(firstBytes==Data([6]) && secondBytes==Data([4]) && sourceBytes==Data([1]))
        print("Native adjustments, dimensions, five codecs, and export collision/overwrite safety verified")
        if let path=ProcessInfo.processInfo.environment["PHOTO_LAB_TEST_RAW"] {
            try awaitBackground {
            let worker=try Worker(),options=AdvancedSettings.defaults.dictionary,settings=Controls().dictionary
            let load=try worker.request(["op":"load","path":path,"advanced":options,"original_options":options["raw_options"]!])
            precondition(load["original_image"] is Data)
            let first=try worker.request(["op":"preview","path":path,"advanced":options,"settings":settings])
            precondition(first["image"] is Data && first["development_cached"] as? Bool==true)
            var edited=settings;edited["exposure"]=0.5
            let second=try worker.request(["op":"preview","path":path,"advanced":options,"settings":edited])
            precondition(second["image"] is Data && second["development_cached"] as? Bool==true)
            precondition(first["image"] as? Data != second["image"] as? Data)
            print("Real LibRaw source, neutral comparison, edited native preview and development reuse verified")
            }
        }
    }
}
