import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Metal
import Darwin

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
        setbuf(stdout,nil) // Preserve diagnostic progress if an assertion traps on CI.
        let headless=ProcessInfo.processInfo.environment["SSS_HEADLESS_CI"]=="1"
        func meter(_ levels:[Float])throws->(ev:Double,median:Double,peak:Double) {
            // Each supplied level is a full row of linear RGB; no gamma conversion.
            let rgba=levels.flatMap{v in (0..<32).flatMap{_ in [v,v,v,Float(1)]}}
            let pixels=try rgba.withUnsafeBufferPointer{try NativePixels(pl_from_linear_rgba($0.baseAddress,32,Int32(levels.count),1))}
            return try NativePipeline.autoExposure(pixels)
        }
        let dark=try meter(Array(repeating:0.045,count:32))
        let neutral=try meter(Array(repeating:0.18,count:32))
        let bright=try meter(Array(repeating:0.72,count:32))
        let backlit=try meter(Array(repeating:0.045,count:30)+[0.95,0.95])
        let black=try meter(Array(repeating:0,count:32))
        precondition(abs(dark.ev-2)<0.01 && abs(neutral.ev)<0.01 && abs(bright.ev+2)<0.01)
        precondition(backlit.ev<0.1 && backlit.ev>=0 && black.ev==0,"Protect highlights and do not amplify a black image")
        precondition(abs(NativePipeline.exposureEV(median:0.01585,peak:0.08727,target:0.036)-1.18)<0.02)
        precondition(NativePipeline.exposureEV(median:0.045,peak:0.95,target:0.18)<0.1)
        precondition(abs(NativePipeline.exposureEV(median:0.02203704,peak:0.8125478,target:0.0325,highlightCeiling:1.2)-0.56)<0.01)
        let rawOptions:[String:Any]=["raw_ev":1.5,"wb":"auto","raw_preserve":0.4]
        let neutralOptions=NativePipeline.meterRawOptions(rawOptions,rawStage:true)
        precondition(neutralOptions["raw_ev"] as? Double==0 && neutralOptions["wb"] as? String=="auto" && neutralOptions["raw_preserve"] as? Double==0.4)
        precondition(NativePipeline.meterRawOptions(rawOptions,rawStage:false)["raw_ev"] as? Double==1.5)
        print("RAW auto exposure metering verified")
        print("Generating synthetic native image")
        let raw=try NativePixels(pl_test_image(320,240))
        // Test the actual floating-point native geometry path, not just UI bounds.
        var cut=CropSettings()
        cut.setRect(CGRect(x:0.5,y:0,width:0.5,height:1))
        let cropped=try raw.cropped(cut,width:160,height:240)
        precondition(cropped.width==160 && cropped.height==240)
        let cropRGB=try NativePipeline.data(pl_rgb8(cropped.pointer,0))
        precondition(cropRGB[0]>=125 && cropRGB[(160-1)*3]>=250,"Crop must sample the correct side of the source")
        cut = .identity;cut.rotateQuarter(1)
        let rotated=try raw.cropped(cut,width:240,height:320)
        let rotationRGB=try NativePipeline.data(pl_rgb8(rotated.pointer,0))
        precondition(rotated.width==240 && rotated.height==320)
        precondition(rotationRGB[0]<3 && rotationRGB[(319*240)*3]>250,"Clockwise quarter turn must rotate the source gradient downwards")
        cut.angle=15
        let (cw,ch)=cut.nativeDimensions(width:raw.width,height:raw.height)
        let straightened=try raw.cropped(cut,width:cw,height:ch)
        precondition(straightened.width==cw && straightened.height==ch)
        // The fixture brightens left to right. Straightening changes
        // the slope with opposite signs for positive and negative angles.
        for angle in [15.0,-15.0] {
            var tilt=CropSettings()
            tilt.angle=angle
            let pixels=try raw.cropped(tilt,width:160,height:120)
            let rgb=try NativePipeline.data(pl_rgb8(pixels.pointer,0))
            let top=Int(rgb[(24*160+80)*3])
            let bottom=Int(rgb[(96*160+80)*3])
            precondition(angle>0 ? bottom>top+10 : top>bottom+10)
        }
        // A narrow crop of a high-resolution RAW must have a full preview
        // sample, even when the old whole-image proxy would be undersized.
        let large=try NativePixels(pl_test_image(2400,1600))
        var narrowCrop=CropSettings()
        narrowCrop.setRect(CGRect(x:0.2,y:0.25,width:0.1,height:0.8))
        let narrowSample=try NativePipeline.cropSample(large,crop:narrowCrop,edge:960)
        precondition(narrowSample.width==180 && narrowSample.height==960)
        let tiny=CropSettings(dictionary:["x":0.4,"y":0.4,"width":0.05,"height":0.05])
        let tinySample=try NativePipeline.cropSample(large,crop:tiny,edge:960)
        precondition(tinySample.width==120 && tinySample.height==80,"Do not upscale crops smaller than the requested resolution")
        var turned=narrowCrop;turned.rotateQuarter(1)
        let rotatedSample=try NativePipeline.cropSample(large,crop:turned,edge:960)
        precondition(rotatedSample.width==960 && rotatedSample.height==180)
        print("Native crop, rotation, straighten, RAW crop sampling and output dimensions verified")
        let baseline=try NativePipeline.loadBaseline()
        let advanced:[String:Any]=["baseline_profile":"default","output_selection":"jpeg_hdr","export_options":["jpeg_quality":50,"avif_quality":50,"avif_bit_depth":10,"avif_chroma":"420"],"hdr_options":["scene_scale":4,"headroom":4,"threshold":0.3,"transition":0.2]]
        let preset=NativePipeline.preset(settings:["hdr":1],advanced:advanced,baseline:baseline)
        let styled=try raw.styled(preset,stage:0).styled(preset,stage:1)
        // Curve bypass must affect actual native pixels, not only the UI.
        var customCurves=AdvancedSettings.defaults
        customCurves.defaultToneIn=[0,0.5,1];customCurves.defaultToneOut=[0,0.25,1]
        customCurves.defaultCoefficients=Array(repeating:[0.05,0.02,-0.02],count:13)
        func curvePixels(_ a:AdvancedSettings)throws->Data {
            let p=NativePipeline.preset(settings:Controls().dictionary,advanced:a.dictionary,baseline:baseline)
            let image=try raw.styled(p,stage:0).styled(p,stage:1)
            return try NativePipeline.data(pl_rgb8(image.pointer,0))
        }
        var edits=LuminanceEdits(base:LuminanceKnots(inputs:[0,1],outputs:[0,1]))
        precondition(edits.handles.press(CGPoint(x:50,y:75),size:CGSize(width:100,height:100),log:false)==0)
        var direct=edits.rendered
        var inserted=AdvancedSettings.defaults
        inserted.defaultToneEdits=edits
        inserted.defaultToneIn=direct.inputs;inserted.defaultToneOut=direct.outputs
        let reopened=try JSONDecoder().decode(AdvancedSettings.self,from:JSONEncoder().encode(inserted))
        let insertedPixels=try curvePixels(reopened)
        let identityPixels=try curvePixels(.defaults)
        precondition(insertedPixels != identityPixels && reopened.activeToneIn==direct.inputs && reopened.activeToneOut==direct.outputs)
        precondition(reopened.activeToneEdits==edits)
        edits.handles.remove(at:0)
        direct=edits.rendered
        inserted.defaultToneEdits=nil
        inserted.defaultToneIn=direct.inputs;inserted.defaultToneOut=direct.outputs
        let removedPixels=try curvePixels(inserted)
        precondition(removedPixels==identityPixels)
        print("Inserted luminance handle survives settings round trip and alters rendered pixels until removed")
        let curveOn=try curvePixels(customCurves)
        customCurves.areCurvesEnabled=false
        let curveOff=try curvePixels(customCurves)
        let noCurves=try curvePixels(.defaults)
        precondition(curveOn != curveOff && curveOff==noCurves,"Bypass must remove both curve effects")
        customCurves.areCurvesEnabled=true
        let restoredCurves=try curvePixels(customCurves)
        precondition(restoredCurves==curveOn,"Re-enabling curves must reproduce the original edited pixels")
        print("Native curve bypass and exact re-enable verified")
        var editControls=Controls();editControls.exposure=0.6;editControls.contrast=0.1
        editControls.saturation=0.2;editControls.vibrance=0.5;editControls.warmth=0.25;editControls.tint=0.1;editControls.hdr=1.3
        var editAdvanced=AdvancedSettings.defaults
        editAdvanced.hueSaturation=Array(repeating:0.25,count:12);editAdvanced.sharpen=0.5
        editAdvanced.rawEV=0.5;editAdvanced.wb="daylight"
        // A textured color checkerboard gives the detail stage real edges;
        // the smooth gradient above is intentionally too flat for sharpening.
        var texturedRGBA=[Float]()
        for y in 0..<64 {
            for x in 0..<64 {
                let value:Float=(x/4+y/4)%2==0 ? 0.1:0.45
                texturedRGBA += [value*0.8,value,value*0.4,1]
            }
        }
        let textured=try texturedRGBA.withUnsafeBufferPointer{try NativePixels(pl_from_linear_rgba($0.baseAddress,64,64,1))}
        func editPixels(_ c:Controls,_ a:AdvancedSettings)throws->Data {
            let p=NativePipeline.preset(settings:c.dictionary,advanced:a.dictionary,baseline:baseline)
            let image=try textured.styled(p,stage:0).styled(p,stage:1)
            return try NativePipeline.data(pl_rgb8(image.pointer,0))
        }
        let editOn=try editPixels(editControls,editAdvanced)
        for section in AdjustmentSection.allCases where section != .raw {
            var off=editAdvanced;off.setSectionEnabled(section,false)
            var expectedControls=editControls,expectedAdvanced=editAdvanced
            switch section {
            case .light:expectedControls.exposure=0;expectedControls.contrast=0
            case .color:expectedControls.saturation=0;expectedControls.vibrance=0;expectedControls.warmth=0;expectedControls.tint=0
            case .hue:expectedAdvanced.hueSaturation=Array(repeating:0,count:12)
            case .detail:expectedAdvanced.sharpen=0
            case .raw:break
            }
            let offPixels=try editPixels(editControls,off)
            let expected=try editPixels(expectedControls,expectedAdvanced)
            precondition(offPixels==expected && offPixels != editOn,"Section should bypass only its own operation")
            off.setSectionEnabled(section,true)
            let restored=try editPixels(editControls,off);precondition(restored==editOn)
        }
        let beforeMaster=editAdvanced
        editAdvanced.areAdjustmentsEnabled=false
        let masterOff=try editPixels(editControls,editAdvanced)
        let neutralEdits=try editPixels(Controls(),.defaults)
        precondition(masterOff==neutralEdits)
        let bypassPreset=NativePipeline.preset(settings:editControls.dictionary,advanced:editAdvanced.dictionary,baseline:baseline)
        precondition(bypassPreset["hdr_strength"] as? Double==1.3)
        precondition((bypassPreset["raw_options"] as? NSDictionary)==(AdvancedSettings.defaults.dictionary["raw_options"] as? NSDictionary))
        editAdvanced.areAdjustmentsEnabled=true
        precondition(editAdvanced==beforeMaster)
        print("Native independent Edit bypass and master restoration verified")


        if ProcessInfo.processInfo.environment["SSS_DISABLE_METAL"]==nil,MTLCreateSystemDefaultDevice() != nil {
            precondition(pl_metal_available() != 0,"Metal shaders must compile on a supported Mac")
            var rich=preset
            rich["live_light"]=["exposure":0.35,"contrast":0.1,"highlights":-0.2,"shadows":0.15,"warmth":0.1,"tint":-0.1]
            rich["slider_approximation"]=["saturation_response":1.2,"vibrance_response":0.9]
            rich["detail_options"]=["sharpen":0.4,"smooth":0.1]
            rich["hue_adjustments"]=["saturation":Array(repeating:0.1,count:12),"luminance":Array(repeating:0.01,count:12),"shift":Array(repeating:8.0,count:12)]
            let before=pl_metal_dispatch_count()
            let gpu=try raw.resized(256,192).styled(rich,stage:0).styled(rich,stage:1)
            let gpuRGB=try NativePipeline.data(pl_rgb8(gpu.pointer,0))
            precondition(pl_metal_dispatch_count()>=before+5,"Resize, baseline, edit and detail must execute Metal kernels")
            pl_set_cpu_only(1)
            let cpu=try raw.resized(256,192).styled(rich,stage:0).styled(rich,stage:1)
            let cpuRGB=try NativePipeline.data(pl_rgb8(cpu.pointer,0))
            pl_set_cpu_only(0)
            let maxError=zip(gpuRGB,cpuRGB).map{abs(Int($0)-Int($1))}.max() ?? 0
            precondition(maxError<=2,"Metal and CPU adjustments differ by more than two 8-bit levels")
            print("Metal resize, tone, color, light and detail verified; maximum CPU/GPU RGB difference: \(maxError)")
        }
        print("Validating CPU/native adjustment output")
        var narrow=preset
        narrow["tone_in"]=[0.0,0.09283122420310974,0.09283122520310974,1.0]
        narrow["tone_out"]=[0.0,0.05,0.1,1.0]
        _=try raw.styled(narrow,stage:0) // Saved direct curves can have sub-float-precision knot spacing.
        let brighter=NativePipeline.preset(settings:["hdr":1,"exposure":0.5],advanced:advanced,baseline:baseline)
        let edited=try raw.styled(brighter,stage:0).styled(brighter,stage:1)
        let metadataImage=try NativePipeline.bitmap(styled,gammaEncode:true)
        let editedImage=try NativePipeline.bitmap(edited,gammaEncode:true)
        precondition(metadataImage.dataProvider!.data! as Data != editedImage.dataProvider!.data! as Data)
        let fm=FileManager.default,tmp=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:tmp,withIntermediateDirectories:false);defer{try? fm.removeItem(at:tmp)}
        let metadataFixture=tmp.appendingPathComponent("metadata-source.jpg")
        let metaDest=CGImageDestinationCreateWithURL(metadataFixture as CFURL,UTType.jpeg.identifier as CFString,1,nil)!
        let inputMetadata:[String:Any]=[
            kCGImagePropertyOrientation as String:6,
            kCGImagePropertyTIFFDictionary as String:["Make":"Test Camera Co","Model":"Capture Model","Artist":"Photographer","Copyright":"Copyright test","ImageDescription":"Capture caption"],
            kCGImagePropertyExifDictionary as String:["DateTimeOriginal":"2026:12:09 12:34:56","LensModel":"Capture lens","FocalLength":50,"FocalLenIn35mmFilm":75,"FNumber":2.8,"ExposureTime":0.01,"ISOSpeedRatings":[200],"ExposureProgram":3,"MeteringMode":5,"Flash":0,"WhiteBalance":1,"UserComment":"Capture note","SubjectArea":[160,120,50,50]],
            kCGImagePropertyExifAuxDictionary as String:["SerialNumber":"body-123","LensSerialNumber":"lens-456"],
            kCGImagePropertyGPSDictionary as String:["Latitude":12.34,"LatitudeRef":"N","Longitude":56.78,"LongitudeRef":"W"]
        ]
        CGImageDestinationAddImage(metaDest,metadataImage,inputMetadata as CFDictionary)
        precondition(CGImageDestinationFinalize(metaDest))
        let originalInfo=PhotoInfo.read(metadataFixture)
        precondition(originalInfo.message==nil && !originalInfo.sections.contains{$0.title=="Studio edits"})
        let camera=originalInfo.sections.first{$0.title=="Camera & capture"}!.fields
        precondition(camera.contains{$0.name=="Shutter" && $0.value=="1/100 s"})
        precondition(camera.contains{$0.name=="ISO" && $0.value=="200"})
        precondition(camera.contains{$0.name=="Lens" && $0.value=="Capture lens"})
        precondition(originalInfo.sections.contains{$0.title.hasPrefix("GPS")})
        let absent=PhotoInfo.read(tmp.appendingPathComponent("missing.jpg"))
        precondition(absent.message != nil && absent.sections.isEmpty)
        let sourceXMP=Data("""
        <x:xmpmeta xmlns:x='adobe:ns:meta/'><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="4"
          xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:CropTop="0.5"
          xmlns:dc="http://purl.org/dc/elements/1.1/">
          <dc:creator><rdf:Seq><rdf:li>Studio contributor</rdf:li></rdf:Seq></dc:creator>
          <dc:rights><rdf:Alt><rdf:li xml:lang="x-default">Studio rights</rdf:li></rdf:Alt></dc:rights>
          <dc:subject><rdf:Bag><rdf:li>Asunción &amp; river</rdf:li><rdf:li>Landscape</rdf:li></rdf:Bag></dc:subject>
        </rdf:Description></rdf:RDF></x:xmpmeta>
        """.utf8)
        let extras:[Int:Data]=[0x9011:Data([2])+Data("-03:00\0".utf8),
                               0x9405:Data([10,255,255,255,167,0,0,0,10]),
                               0x8822:Data([3,0,3])]
        let captureMetadata=NativePipeline.captureProperties(metadataFixture,raw:[
            "Entries":extras,"XMP":sourceXMP,"{TIFF}":["Make":"Fallback"],"{Exif}":["LensMake":"Lens brand"]])
        func checkCredits(_ packet:Data?,_ stage:String) {
            let xml=String(decoding:packet ?? Data(),as:UTF8.self)
            precondition(xml.contains("Studio contributor"),stage+" explicit XMP creator")
            precondition(xml.contains("Studio rights"),stage+" explicit XMP rights")
        }
        checkCredits(captureMetadata["XMP"] as? Data,"RAW")
        let wrapped=Data("<?xpacket begin=\"\u{FEFF}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n".utf8)
            + sourceXMP + Data("\n<?xpacket end=\"w\"?>".utf8)
        checkCredits(NativePipeline.captureProperties(metadataFixture,raw:["XMP":wrapped])["XMP"] as? Data,"wrapped XMP")
        let captureExif=captureMetadata[kCGImagePropertyExifDictionary as String] as! [String:Any]
        precondition(captureExif["ExposureProgram"] as? Int==3 && captureExif["FocalLenIn35mmFilm"] as? Int==75)
        precondition(captureExif["BodySerialNumber"] as? String=="body-123" && captureExif["LensSerialNumber"] as? String=="lens-456")
        precondition(captureExif["SubjectArea"]==nil && captureExif["PixelXDimension"]==nil)
        precondition(captureMetadata[kCGImagePropertyOrientation as String] as? Int==1)
        for format in ["jpeg_sdr","jpeg_hdr","avif_sdr","avif_pq"] {
            print("Encoding \(format)")
            let before=pl_metal_dispatch_count()
            let (bytes,actual)=try NativePipeline.encode(raw:raw,styled:styled,preset:preset,format:format,metadata:captureMetadata)
            if format.hasPrefix("avif") {
                precondition(String(decoding:bytes[4..<12],as:UTF8.self)=="ftypavif")
                precondition(bytes.range(of:Data("av01".utf8)) != nil)
            }
            precondition(actual==format)
            let readback=try NativePipeline.decodeEncodedPreview(bytes,format:format)
            precondition(readback.image.width==320 && readback.image.height==240 && readback.sdr.width==320 && readback.sdr.height==240)
            if format=="jpeg_hdr" || format=="avif_pq" {
                let ci=CIImage(cgImage:readback.image)
                let ctx=CIContext(options:[.workingColorSpace:NativePipeline.linear])
                var rgba=[Float](repeating:0,count:320*240*4)
                rgba.withUnsafeMutableBytes{ctx.render(ci,toBitmap:$0.baseAddress!,rowBytes:320*16,bounds:ci.extent,format:.RGBAf,colorSpace:NativePipeline.linear)}
                let peak=stride(from:0,to:rgba.count,by:4).map{max(rgba[$0],rgba[$0+1],rgba[$0+2])}.max() ?? 0
                print("Encoded preview readback \(format) peak \(peak)")
                precondition(peak>1,"The decoded encoded preview must retain genuine HDR")
            } else {precondition(readback.image===readback.sdr)}

            if format=="jpeg_hdr",pl_metal_available() != 0 {precondition(pl_metal_dispatch_count()>before,"HDR generation must execute on Metal")}
            guard let src=CGImageSourceCreateWithData(bytes as CFData,nil),
                  let props=CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [String:Any] else{fatalError("Unreadable "+format)}
            precondition((props[kCGImagePropertyPixelWidth as String] as? Int)==320)
            precondition((props[kCGImagePropertyPixelHeight as String] as? Int)==240)
            let exportExif=props[kCGImagePropertyExifDictionary as String] as? [String:Any] ?? [:]
            let exportTIFF=props[kCGImagePropertyTIFFDictionary as String] as? [String:Any] ?? [:]
            let exportGPS=props[kCGImagePropertyGPSDictionary as String] as? [String:Any] ?? [:]
            precondition(exportExif["DateTimeOriginal"] as? String=="2026:12:09 12:34:56",format+" capture time")
            precondition(exportExif["LensModel"] as? String=="Capture lens",format+" lens")
            precondition(exportExif["LensMake"] as? String=="Lens brand",format+" RAW lens fallback")
            precondition(exportExif["OffsetTimeOriginal"] as? String=="-03:00",format+" RAW timezone")
            guard let description=CGImageSourceCopyMetadataAtIndex(src,0,nil) else{fatalError("Missing metadata")}
            precondition(CGImageMetadataCopyStringValueWithPath(description,nil,"xmp:Rating" as CFString) as String? == "4",format+" rating")
            precondition(CGImageMetadataCopyStringValueWithPath(description,nil,"dc:subject[0]" as CFString) as String? == "Asunción & river",format+" keywords")
            precondition(bytes.range(of:Data("CropTop".utf8))==nil)
            precondition(bytes.range(of:Data([0x94,5,0,10,0,0,0,1])) != nil,format+" elevation")
            precondition(exportExif["ExposureProgram"] as? Int==3 && exportExif["FocalLenIn35mmFilm"] as? Int==75,format+" exposure details")
            precondition(exportExif["BodySerialNumber"] as? String=="body-123" && exportExif["LensSerialNumber"] as? String=="lens-456",format+" serial metadata")
            precondition(exportExif["UserComment"] as? String=="Capture note" && exportExif["WhiteBalance"] as? Int==1,format+" capture notes and white balance")
            precondition(exportExif["PixelXDimension"] as? Int==320 && exportExif["PixelYDimension"] as? Int==240,format+" EXIF dimensions")
            precondition(exportTIFF["Make"] as? String=="Test Camera Co" && exportTIFF["ImageDescription"] as? String=="Capture caption",format+" descriptive metadata")
            precondition(abs(((exportGPS["Latitude"] as? NSNumber)?.doubleValue ?? 0)-12.34)<0.01,format+" GPS")
            precondition((props[kCGImagePropertyOrientation as String] as? Int ?? 1)==1,format+" output orientation")
            // Re-export an already rendered input and reopen a renamed file without its sidecar.
            let ext=format.hasPrefix("jpeg") ? ".jpg":".avif"
            let original=tmp.appendingPathComponent("Cámara & "+format+ext)
            try bytes.write(to:original)
            checkCredits(NativePipeline.captureProperties(original)["XMP"] as? Data,format+" readback")
            let copy=VirtualPhotoCopy()
            var settings=AdvancedSettings.defaults
            settings.outputFormat=format
            var controls=Controls();controls.exposure=0.25;controls.saturation=0.2821;controls.warmth = -0.8993
            let snapshot=UnsavedSettings(controls:controls,advanced:settings,editTouched:true,curvesTouched:false)
            let editor=try JSONSerialization.jsonObject(with:JSONEncoder().encode(snapshot))
            let engine=try Worker()
            let job=NativePipeline.preset(settings:controls.dictionary,advanced:settings.dictionary,baseline:baseline,renderedSource:true)
            let estimate=try engine.export(original,preset:job,folder:tmp,editor:editor,virtualCopy:copy,measureOnly:true)
            let report=try engine.export(original,preset:job,folder:tmp,editor:editor,virtualCopy:copy)
            let paired=try ExportedPhotoImport(image:URL(fileURLWithPath:report["file"] as! String))
            let standalone=tmp.appendingPathComponent("moved-"+format+ext)
            try fm.moveItem(at:URL(fileURLWithPath:report["file"] as! String),to:standalone)
            let saved=try Data(contentsOf:standalone)
            precondition((estimate["sizes"] as? [String:Int64])?[format]==Int64(saved.count),format+" exact size with settings")
            guard let embedded=EmbeddedRecipe.read(standalone) else{fatalError(format+" missing recipe")}
            precondition(!String(decoding:embedded.data,as:UTF8.self).contains("source_path"))
            let inspected=PhotoInfo.read(standalone)
            precondition(inspected.message==nil && inspected.subtitle.contains("320 × 240"))
            let edits=inspected.sections.first{$0.title=="Studio edits"}!.fields
            precondition(edits.contains{$0.name=="Original" && $0.value==original.lastPathComponent})
            precondition(edits.contains{$0.name=="Exposure" && $0.value=="0.25 EV"})
            precondition(edits.contains{$0.name=="Saturation" && $0.value=="28.21%"})
            precondition(edits.contains{$0.name=="HDR boost"} == !format.hasSuffix("sdr"))
            let recipeFields=inspected.sections.first{$0.title=="Full Studio recipe"}!.fields
            let matrix=recipeFields.first{$0.name=="Pipeline preset › color coefficients"}?.matrix
            precondition(matrix?.rows.count==13 && matrix?.rows.first?.count==3)
            let tone=recipeFields.first{$0.name=="Pipeline preset › tone curve"}!.curve!
            let inputs=job["tone_in"] as! [Double],outputs=job["tone_out"] as! [Double]
            precondition(tone.points.count==inputs.count && inputs.count==outputs.count)
            for (i,p) in tone.points.enumerated() {
                precondition(abs(Double(p.x)-inputs[i])<1e-14 && abs(Double(p.y)-outputs[i])<1e-14)
            }
            let infoTags=inspected.sections.first{$0.title=="XMP"}!.fields
            precondition(infoTags.contains{$0.name=="sss:SourceSHA256" && $0.value==embedded.digest})
            precondition(!infoTags.contains{$0.name=="sss:Recipe"})
            let reopened=try ExportedPhotoImport(image:standalone)
            precondition(reopened.sidecar.virtualCopy==copy && reopened.sidecar.editorSettings==snapshot)
            precondition(reopened.sidecar.sourcePath==nil && reopened.sourceName==original.lastPathComponent)
            precondition(reopened.resolve(known:[],associated:[])==original)
            let wrong=tmp.appendingPathComponent("other-"+format).appendingPathComponent(original.lastPathComponent)
            try fm.createDirectory(at:wrong.deletingLastPathComponent(),withIntermediateDirectories:true)
            try Data(repeating:0,count:bytes.count).write(to:wrong)
            precondition(!reopened.matchesSource(wrong))
            precondition(saved.range(of:Data([0x94,5,0,10,0,0,0,1])) != nil,format+" re-export camera elevation")
            let container=pl_rendered_properties(standalone.path,ext==".avif" ? 1:0) as! [String:Any]
            checkCredits(container["XMP"] as? Data,format+" re-export")
            let again=CGImageSourceCreateWithData(saved as CFData,nil)!
            let tags=CGImageSourceCopyMetadataAtIndex(again,0,nil)!
            precondition(CGImageMetadataCopyStringValueWithPath(tags,nil,"xmp:Rating" as CFString) as String? == "4",format+" re-export rating")
            precondition(CGImageMetadataCopyStringValueWithPath(tags,nil,"dc:subject[0]" as CFString) as String? == "Asunción & river",format+" re-export keywords")
            let embeddedJSON=try JSONSerialization.jsonObject(with:embedded.data) as! [String:Any]
            let local=try JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:report["sidecar"] as! String))) as! [String:Any]
            for document in [embeddedJSON,local] {
                precondition(document["sss_version"] as? String==StudioBuild.version)
                precondition(document["photo_lab_sidecar_version"] as? Int==1)
                precondition(document["processing_engine_version"] as? Int==1)
            }
            precondition(edits.contains{$0.name=="SSS version" && $0.value==StudioBuild.version})
            precondition(edits.contains{$0.name=="Recipe version" && $0.value=="1"})
            precondition(edits.contains{$0.name=="Engine version" && $0.value=="1"})
            let oldFields=PhotoInfo.versionFields(["photo_lab_sidecar_version":1])
            precondition(oldFields.map(\.value)==["Unknown","1","Unknown"])
            for (key,field) in OriginalDates.xmpNames {
                let value=CGImageMetadataCopyStringValueWithPath(tags,nil,("sss:"+field) as CFString) as String?
                precondition(value != nil && value==embeddedJSON[key] as? String && value==local[key] as? String,field)
            }
            precondition(embeddedJSON["source_archive_date"] as? String=="2026-12-09")
            precondition(local["source_sha256"] as? String==embedded.digest)
            let archiveRoot=tmp.appendingPathComponent("archive-"+format)
            let prefix="261209_"+original.pathExtension.uppercased()
            let daily=archiveRoot.appendingPathComponent((format.hasPrefix("jpeg") ? "2026/":"")+prefix+"_Camera")
            try fm.createDirectory(at:daily,withIntermediateDirectories:true)
            let archived=daily.appendingPathComponent(original.deletingPathExtension().lastPathComponent+"__2"+ext)
            try fm.moveItem(at:original,to:archived)
            try fm.copyItem(at:wrong,to:daily.appendingPathComponent(original.lastPathComponent))
            let archive=OriginalArchive(roots:[archiveRoot])
            precondition(reopened.resolve(known:[],associated:[],archive:archive)==archived)
            precondition(paired.resolve(known:[],associated:[],archive:archive)==archived)
            precondition(reopened.locate(in:OriginalArchive(roots:[daily]))==archived)
            let duplicate=archiveRoot.appendingPathComponent(prefix)
            try fm.createDirectory(at:duplicate,withIntermediateDirectories:true)
            try fm.copyItem(at:archived,to:duplicate.appendingPathComponent(original.lastPathComponent))
            precondition(reopened.locate(in:OriginalArchive(roots:[archiveRoot]))==nil)
            let properties=CGImageSourceCopyPropertiesAtIndex(again,0,nil) as! [String:Any]
            let note=(properties[kCGImagePropertyExifDictionary as String] as? [String:Any])?["UserComment"] as? String ?? ""
            precondition(note.hasPrefix("SSS [Source "+original.lastPathComponent) && note.hasSuffix("]\n\nCapture note"),format+" note: "+note)
            precondition(note.prefix(while:{$0 != "\n"}).utf16.count<=255)
            if format.hasSuffix("sdr") {precondition(note.contains("2026-12-09"))}
            precondition(note.contains("Exposure 0.25 EV") && note.contains("Saturation 28.21%") && note.contains("Warmth -89.93%"))
            precondition(note.contains(format.hasPrefix("jpeg") ? "320x240 Q40":"320x240 QP38"))
            precondition(note.contains("HDR boost")==(!format.hasSuffix("sdr")))
            precondition(!note.contains(tmp.path))
            var updated=embeddedJSON
            updated["pipeline_preset"]=["live_light":["exposure":-0.5]]
            let replacement=EmbeddedRecipe.userComment(note,document:updated,sourceHDR:false)
            precondition(replacement.hasSuffix("\n\nCapture note") && replacement.contains("Exposure -0.5 EV"))
            precondition(!replacement.contains("Exposure 0.25 EV") && replacement.components(separatedBy:"SSS [Source ").count==2)
            let lens=(properties[kCGImagePropertyExifDictionary as String] as? [String:Any])?["LensModel"] as? String
            precondition(lens=="Capture lens" && properties[kCGImagePropertyGPSDictionary as String] != nil)
            let tiff=properties[kCGImagePropertyTIFFDictionary as String] as! [String:Any]
            precondition(tiff["Artist"] as? String=="Photographer" && tiff["Copyright"] as? String=="Copyright test")
            if format=="jpeg_hdr" {
                precondition(saved.withUnsafeBytes{pl_test_uhdr_decode($0.baseAddress,$0.count,320,240)}==1)
            }
            if format=="jpeg_hdr" {
                // Independently decode the gain map with libultrahdr; a real
                // brighter-than-white pixel is required even on hosted VMs.
                precondition(bytes.withUnsafeBytes{pl_test_uhdr_decode($0.baseAddress,$0.count,320,240)}==1,"Ultra HDR gain-map reconstruction failed")
            }
            if !headless && (format=="jpeg_hdr" || format=="avif_pq") {
                guard let expanded=CIImage(data:bytes,options:[.expandToHDR:true]) else{fatalError("Missing HDR")}
                precondition(expanded.contentHeadroom>1,format)
            }
            print("Native \(format): \(bytes.count) bytes, decoded 320×240; EXIF, GPS and output geometry verified")
        }
        var savedCrop=CropSettings();savedCrop.setRect(CGRect(x:0.25,y:0.25,width:0.5,height:0.5))
        let croppedRAW=try raw.cropped(savedCrop,width:160,height:120)
        let croppedStyled=try croppedRAW.styled(preset,stage:0).styled(preset,stage:1)
        let (cropJPEG,_)=try NativePipeline.encode(raw:croppedRAW,styled:croppedStyled,preset:preset,format:"jpeg_hdr",metadata:captureMetadata)
        let cropMetadata=CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(cropJPEG as CFData,nil)!,0,nil) as! [String:Any]
        let cropExif=cropMetadata[kCGImagePropertyExifDictionary as String] as! [String:Any]
        precondition(cropExif["PixelXDimension"] as? Int==160 && cropExif["PixelYDimension"] as? Int==120)
        precondition(cropJPEG.withUnsafeBytes{pl_test_uhdr_decode($0.baseAddress,$0.count,160,120)}==1,
                     "HDR gain map must remain aligned after crop")
        var eight=preset;var ex=advanced["export_options"] as! [String:Any];ex["avif_bit_depth"]=8;eight["export_options"]=ex
        let (encoded,_)=try NativePipeline.encode(raw:raw,styled:styled,preset:eight,format:"avif_sdr")
        precondition(CGImageSourceCreateWithData(encoded as CFData,nil) != nil)
        let avifSource=tmp.appendingPathComponent("ordinary.avif")
        try encoded.write(to:avifSource)
        let (decodedAVIF,aw,ah)=try NativePipeline.develop(avifSource,options:[:],edge:0)
        precondition(aw==320 && ah==240 && decodedAVIF.width==aw)
        let map=AuxiliaryImage.Map(width:256,height:8,nativeWidth:256,nativeHeight:8,
                                  values:(0..<2048).map{Float($0%256)/255})
        guard let mapData=map.avif(),let mapSource=CGImageSourceCreateWithData(mapData as CFData,nil),
              let mapImage=CGImageSourceCreateImageAtIndex(mapSource,0,nil) else{fatalError("Lossless AVIF map")}
        precondition(mapImage.width==256 && mapImage.height==8)
        precondition(String(decoding:mapData[4..<12],as:UTF8.self)=="ftypavif")
        let (w,h)=NativePipeline.fit(6000,4000,boxWidth:3840,boxHeight:3840);precondition(w==3840 && h==2560)
        for (edge,short) in [(720,480),(960,640)] {
            let options=["long_edge":edge]
            precondition(NativePipeline.target(6000,4000,options:options)==(edge,short))
            precondition(NativePipeline.target(4000,6000,options:options)==(short,edge))
            precondition(NativePipeline.target(600,400,options:options)==(600,400))
        }
        // Use an actual encoded JPEG, not a disguised RAW fixture. Check
        // color-managed decode, row orientation, preview, crop and publication.
        // Existing HDR sources must use their actual gain, not RAW scene synthesis.
        let hdrSource=tmp.appendingPathComponent("existing-hdr.jpg")
        let (hdrFixture,_)=try NativePipeline.encode(raw:raw,styled:styled,preset:preset,format:"jpeg_hdr")
        try hdrFixture.write(to:hdrSource)
        if !headless {
            precondition(AuxiliaryImage.hasHDR(hdrSource))
            precondition(AuxiliaryImage.calibratedHDR(hdrSource) != nil)
            let sdrPreset=NativePipeline.preserveJPEG(preset,source:hdrSource,forceSDR:true)
            precondition(sdrPreset["output_selection"] as? String=="jpeg_sdr")
            let sdrFolder=tmp.appendingPathComponent("strip-hdr");try FileManager.default.createDirectory(at:sdrFolder,withIntermediateDirectories:true)
            let sdrResult=try Worker().export(hdrSource,preset:sdrPreset,folder:sdrFolder,editor:NSNull())
            let sdrURL=URL(fileURLWithPath:sdrResult["file"] as! String)
            precondition(!AuxiliaryImage.hasHDR(sdrURL) && (sdrResult["sizes"] as? [String:Any])?["jpeg_sdr"] != nil)
            let originalSDR=try AuxiliaryImage.decodedPixels(hdrSource,width:320,height:240,hdr:false)
            let originalHDR=try AuxiliaryImage.decodedPixels(hdrSource,width:320,height:240,hdr:true)
            let neutralHDR=try originalSDR.styled(preset,stage:0).styled(preset,stage:1)
            let (preserved,_)=try NativePipeline.encode(raw:originalSDR,styled:neutralHDR,preset:preset,format:"jpeg_hdr",sourceHDR:originalHDR)
            precondition(preserved.withUnsafeBytes{pl_test_uhdr_decode($0.baseAddress,$0.count,320,240)}==1)
            precondition(AuxiliaryImage.available(hdrSource).contains(.hdr))
            precondition(AuxiliaryImage.map(hdrSource,kind:.hdr)?.avif() != nil)
            print("Original HDR native decoding, gain map inspection and re-encoding verified")
        }
        let jpegSource=tmp.appendingPathComponent("ordinary.JPG")
        let jpegContext=CGContext(data:nil,width:320,height:240,bitsPerComponent:8,bytesPerRow:1280,
            space:NativePipeline.srgb,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        jpegContext.setFillColor(red:0.2,green:0.6,blue:0.8,alpha:1)
        jpegContext.fill(CGRect(x:0,y:0,width:320,height:120))
        jpegContext.setFillColor(red:0.8,green:0.3,blue:0.2,alpha:1)
        jpegContext.fill(CGRect(x:0,y:120,width:320,height:120))
        let jpegDest=CGImageDestinationCreateWithURL(jpegSource as CFURL,UTType.jpeg.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(jpegDest,jpegContext.makeImage()!,[kCGImageDestinationLossyCompressionQuality:1] as CFDictionary)
        precondition(CGImageDestinationFinalize(jpegDest))
        let rotatedJPEG=tmp.appendingPathComponent("orientation.jpg")
        let orientationDest=CGImageDestinationCreateWithURL(rotatedJPEG as CFURL,UTType.jpeg.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(orientationDest,jpegContext.makeImage()!,[kCGImagePropertyOrientation:6,kCGImageDestinationLossyCompressionQuality:1] as CFDictionary)
        precondition(CGImageDestinationFinalize(orientationDest))
        let (oriented,ow,oh)=try NativePipeline.develop(rotatedJPEG,options:[:],edge:0)
        precondition(ow==240 && oh==320 && oriented.width==240 && oriented.height==320)
        let originalJPEG=try Data(contentsOf:jpegSource)
        precondition(!AuxiliaryImage.hasHDR(jpegSource))
        precondition(NativePipeline.preserveJPEG(preset,source:jpegSource)["output_selection"] as? String=="jpeg_sdr")
        let (decodedJPEG,jw,jh)=try NativePipeline.develop(jpegSource,options:[:],edge:0)
        precondition(jw==320 && jh==240 && decodedJPEG.width==320 && decodedJPEG.height==240)
        let originalRGB=try NativePipeline.data(pl_rgb8(decodedJPEG.pointer,1))
        precondition(abs(Int(originalRGB[0])-204)<5 && abs(Int(originalRGB[1])-77)<5)
        precondition(abs(Int(originalRGB[(239*320)*3])-51)<5)
        var jpegAdvanced=AdvancedSettings.defaults;jpegAdvanced.outputFormat="jpeg_sdr";jpegAdvanced.jpegQuality=75;jpegAdvanced.longEdge=320
        let jpegPreset=NativePipeline.preset(settings:Controls().dictionary,advanced:jpegAdvanced.dictionary,baseline:baseline,renderedSource:true)
        let jpegStyled=try decodedJPEG.styled(jpegPreset,stage:0).styled(jpegPreset,stage:1)
        let styledRGB=try NativePipeline.data(pl_rgb8(jpegStyled.pointer,0))
        precondition(zip(originalRGB,styledRGB).allSatisfy{abs(Int($0)-Int($1))<=1},"Neutral JPEG compression must preserve decoded colors")
        try awaitBackground {
            let worker=try Worker()
            let loaded=try worker.request(["op":"load","path":jpegSource.path,"advanced":jpegAdvanced.dictionary,"original_options":[:]])
            let original=(loaded["original_image"] as! PreviewBitmap).image
            precondition(original.dataProvider!.data! as Data==originalRGB && loaded["width"] as? Int==320)
            let editor=try worker.request(["op":"crop_preview","path":jpegSource.path,"advanced":jpegAdvanced.dictionary,"settings":Controls().dictionary])
            let editorImage=(editor["image"] as! PreviewBitmap).image
            precondition(editorImage.dataProvider!.data! as Data==styledRGB)
            let preview=try worker.request(["op":"preview","path":jpegSource.path,"advanced":jpegAdvanced.dictionary,"settings":Controls().dictionary])
            precondition(preview["development_cached"] as? Bool==true && preview["preview_format"] as? String=="jpeg_sdr")
            let miniature=try worker.request(["op":"filmstrip_thumbnail","path":jpegSource.path,"advanced":jpegAdvanced.dictionary,"settings":Controls().dictionary,"include_original":true])
            let mini=miniature["raster"] as! CarouselRaster
            precondition(mini.image.width<=384 && mini.image.height<=384 && mini.original != nil)
            precondition(miniature["image"]==nil && miniature["encode_preview"]==nil && miniature["encode_ms"]==nil)
            let originalThumbnail=try worker.request(["op":"thumbnail_bitmap","path":jpegSource.path])
            precondition((originalThumbnail["raster"] as? CarouselRaster)?.image.width==320 && originalThumbnail["image"]==nil)
            let live=try worker.request(["op":"live_preview","path":jpegSource.path,"advanced":jpegAdvanced.dictionary,"settings":Controls().dictionary])
            let display=live["display"] as! LiveDisplayFrame
            precondition(display.image.width==320 && display.image.height==240 && live["image"]==nil && live["encode_ms"]==nil)
            let encoded=(live["encode_preview"] as! ()->[String:Any])()
            precondition(encoded["image"] as? Data==preview["image"] as? Data && encoded["preview_format"] as? String=="jpeg_sdr")
            var lowerQuality=jpegAdvanced;lowerQuality.jpegQuality=35
            let qualityLive=try worker.request(["op":"live_preview","path":jpegSource.path,"advanced":lowerQuality.dictionary,"settings":Controls().dictionary])
            precondition((qualityLive["display"] as! LiveDisplayFrame).image === display.image,"Encoding settings must reuse the exact display bitmap")
            let qualityEncoded=(qualityLive["encode_preview"] as! ()->[String:Any])()
            precondition(qualityEncoded["image"] is Data && qualityEncoded["image"] as? Data != encoded["image"] as? Data)
            var smaller=jpegAdvanced;smaller.longEdge=240
            let smallLive=try worker.request(["op":"live_preview","path":jpegSource.path,"advanced":smaller.dictionary,"settings":Controls().dictionary])
            let smallFrame=smallLive["display"] as! LiveDisplayFrame
            precondition(smallFrame.image !== display.image && smallFrame.image.width==240)
            // The same HDR pixel generator supplies the float display and actual gain map.
            var hdrAdvanced=jpegAdvanced;hdrAdvanced.outputFormat="jpeg_hdr"
            let hdrLive=try worker.request(["op":"live_preview","path":jpegSource.path,"advanced":hdrAdvanced.dictionary,"settings":Controls().dictionary])
            let hdrFrame=hdrLive["display"] as! LiveDisplayFrame
            precondition(hdrFrame.image.bitsPerComponent==16 && hdrFrame.image.bitmapInfo.contains(.floatComponents))
            precondition(hdrFrame.sdr.bitsPerComponent==8 && hdrLive["image"]==nil)
            let samples=hdrFrame.image.dataProvider!.data! as Data
            let peak=samples.withUnsafeBytes{raw in raw.bindMemory(to:UInt16.self).max() ?? 0}
            print("Direct HDR half-float peak bits: \(String(peak,radix:16))")
            precondition(peak>0x3c00,"Direct HDR must contain values brighter than SDR white")
            var mapQuality=hdrAdvanced;mapQuality.mapQuality=50
            let mapLive=try worker.request(["op":"live_preview","path":jpegSource.path,"advanced":mapQuality.dictionary,"settings":Controls().dictionary])
            precondition((mapLive["display"] as! LiveDisplayFrame).image === hdrFrame.image,"Gain-map encoding controls do not change display pixels")
            var hdrStrength=Controls();hdrStrength.hdr=0.5
            let mapped=try worker.request(["op":"live_preview","path":jpegSource.path,"advanced":mapQuality.dictionary,"settings":hdrStrength.dictionary])
            let mappedFrame=mapped["display"] as! LiveDisplayFrame
            precondition(mappedFrame.image !== hdrFrame.image && mappedFrame.sdr === hdrFrame.sdr,"HDR mapping invalidates just the HDR bitmap")
            precondition(mappedFrame.image.dataProvider!.data! as Data != samples)
            print("Direct SDR and HDR display bitmaps, encoding-only reuse and mapping invalidation verified")
            var cropped=jpegAdvanced
            var jpegCrop=CropSettings();jpegCrop.setRect(CGRect(x:0.25,y:0.25,width:0.5,height:0.5));cropped.crop=jpegCrop
            let cropPreview=try worker.request(["op":"preview","path":jpegSource.path,"advanced":cropped.dictionary,"settings":Controls().dictionary,"comparison_options":[:]])
            precondition(cropPreview["development_cached"] as? Bool==false && cropPreview["target_width"] as? Int==160 && cropPreview["target_height"] as? Int==120)
            let comparison=(cropPreview["comparison_image"] as! PreviewBitmap).image
            precondition(comparison.width==160 && comparison.height==120)
            let region=try NativePipeline.cropSample(decodedJPEG,crop:jpegCrop,edge:1440)
            let expected=try NativePipeline.data(pl_rgb8(region.pointer,1))
            precondition(comparison.dataProvider!.data! as Data==expected,"Comparison must use the exact unedited region")
            var changed=Controls();changed.exposure=0.5
            let adjusted=try worker.request(["op":"preview","path":jpegSource.path,"advanced":cropped.dictionary,"settings":changed.dictionary,"comparison_options":[:]])
            precondition((adjusted["comparison_image"] as! PreviewBitmap).image === comparison)
            precondition(adjusted["image"] as? Data != cropPreview["image"] as? Data)
            var rotated=jpegCrop;rotated.rotateQuarter(1);cropped.crop=rotated
            let turned=try worker.request(["op":"preview","path":jpegSource.path,"advanced":cropped.dictionary,"settings":changed.dictionary,"comparison_options":[:]])
            let turnedImage=(turned["comparison_image"] as! PreviewBitmap).image
            precondition(turnedImage.width==120 && turnedImage.height==160)
            let restored=try worker.request(["op":"preview","path":jpegSource.path,"advanced":jpegAdvanced.dictionary,"settings":changed.dictionary,"comparison_options":[:]])
            precondition(restored["comparison_image"]==nil && restored["development_cached"] as? Bool==true)
            let switched=try worker.request(["op":"preview","path":rotatedJPEG.path,"advanced":jpegAdvanced.dictionary,"settings":changed.dictionary])
            precondition(switched["development_cached"] as? Bool==false)
            let revisited=try worker.request(["op":"preview","path":jpegSource.path,"advanced":jpegAdvanced.dictionary,"settings":changed.dictionary])
            precondition(revisited["development_cached"] as? Bool==true && revisited["image"] as? Data==restored["image"] as? Data)
            let replaceable=tmp.appendingPathComponent("replaceable.jpg")
            try originalJPEG.write(to:replaceable)
            let fresh=try worker.request(["op":"preview","path":replaceable.path,"advanced":jpegAdvanced.dictionary,"settings":changed.dictionary])
            precondition(fresh["development_cached"] as? Bool==false)
            try Data(contentsOf:rotatedJPEG).write(to:replaceable)
            try FileManager.default.setAttributes([.modificationDate:Date().addingTimeInterval(60)],ofItemAtPath:replaceable.path)
            let replaced=try worker.request(["op":"preview","path":replaceable.path,"advanced":jpegAdvanced.dictionary,"settings":changed.dictionary])
            precondition(replaced["development_cached"] as? Bool==false && replaced["width"] as? Int==240 && replaced["height"] as? Int==320)
            print("Developed sample cache reuses revisited photos and invalidates modified files")
            let measured=try worker.request(["op":"measure_export","path":jpegSource.path,"advanced":jpegAdvanced.dictionary,"settings":Controls().dictionary])
            let output=try worker.request(["op":"export","path":jpegSource.path,"advanced":jpegAdvanced.dictionary,"settings":Controls().dictionary,"destination":tmp.path,"editor_settings":[:]])
            let outputURL=URL(fileURLWithPath:output["file"] as! String)
            precondition(outputURL.resolvingSymlinksInPath() != jpegSource.resolvingSymlinksInPath())
            precondition(output["target_width"] as? Int==320 && output["target_height"] as? Int==240)
            let settingsURL=URL(fileURLWithPath:output["sidecar"] as! String)
            precondition(settingsURL.lastPathComponent==outputURL.lastPathComponent+".sss.json")
            let originalExport=try Data(contentsOf:outputURL)
            let jpegProperties=NativePipeline.captureProperties(outputURL)
            let summary=(jpegProperties["{Exif}"] as? [String:Any])?["UserComment"] as? String ?? ""
            precondition(summary.contains("SSS [Source "+jpegSource.lastPathComponent))
            precondition(summary.contains("JPEG SDR") && !summary.contains("HDR boost"))
            let copy=VirtualPhotoCopy(createdAt:Date(timeIntervalSince1970:1_765_000_000.123))
            precondition((measured["sizes"] as? [String:Int64]) == (output["sizes"] as? [String:Int64]),"Measured export bytes must match published export")
            var variantRequest:[String:Any]=["op":"export","path":jpegSource.path,"advanced":jpegAdvanced.dictionary,"settings":changed.dictionary,"destination":tmp.path,"editor_settings":[:],"virtual_copy":copy]
            let variant=try worker.request(variantRequest)
            let variantURL=URL(fileURLWithPath:variant["file"] as! String)
            let variantSidecar=URL(fileURLWithPath:variant["sidecar"] as! String)
            precondition(variantURL.lastPathComponent==copy.stem(for:jpegSource)+".jpg")
            let metadata=try JSONSerialization.jsonObject(with:Data(contentsOf:variantSidecar)) as! [String:Any]
            let storedCopy=try JSONDecoder().decode(VirtualPhotoCopy.self,from:JSONSerialization.data(withJSONObject:metadata["virtual_copy"]!))
            precondition(storedCopy==copy && metadata["source_path"] as? String==jpegSource.resolvingSymlinksInPath().path)
            variantRequest["settings"]=Controls().dictionary
            variantRequest["overwrite"]=["file":variantURL.lastPathComponent,"sidecar":variantSidecar.lastPathComponent]
            let resaved=try worker.request(variantRequest)
            precondition(resaved["file"] as? String==variantURL.path)
            let unchangedExport=try Data(contentsOf:outputURL)
            precondition(unchangedExport==originalExport)
            let untouched=try Data(contentsOf:jpegSource);precondition(untouched==originalJPEG)
        }
        print("Ordinary JPEG decode, neutral color, cropped preview and safe recompression verified")
        let source=tmp.appendingPathComponent("test.CR3");try Data([1]).write(to:source)
        let fastJPEG=NativePipeline.embeddedThumbnailBitmap(jpegSource)
        precondition(fastJPEG != nil && max(fastJPEG!.width,fastJPEG!.height)<=384)
        precondition(NativePipeline.embeddedThumbnailBitmap(source)==nil,"Invalid RAW with no embedded preview must return without development")
        print("Lightweight embedded/JPEG preview extraction verified")

        let first=try ExportPairWriter.publish(source:source,folder:tmp,stem:"test",ext:".jpg",image:Data([2]),overwrite:nil){_ in Data([3])}
        precondition(first.1.deletingLastPathComponent().resolvingSymlinksInPath().path==tmp.appendingPathComponent(".sss",isDirectory:true).resolvingSymlinksInPath().path)
        precondition(!fm.fileExists(atPath:tmp.appendingPathComponent("test.photolab.json").path))
        precondition(first.1.lastPathComponent=="test.jpg.sss.json")
        let avif=try ExportPairWriter.publish(source:source,folder:tmp,stem:"test",ext:".avif",image:Data([14]),overwrite:nil){_ in Data([15])}
        precondition(avif.0.lastPathComponent=="test.avif" && avif.1.lastPathComponent=="test.avif.sss.json")
        let second=try ExportPairWriter.publish(source:source,folder:tmp,stem:"test",ext:".jpg",image:Data([4]),overwrite:nil){_ in Data([5])}
        precondition(first.0 != second.0 && first.1 != second.1)
        _=try ExportPairWriter.publish(source:source,folder:tmp,stem:"test",ext:".jpg",image:Data([6]),overwrite:["file":first.0.lastPathComponent,"sidecar":first.1.lastPathComponent]){_ in Data([7])}
        let firstBytes=try Data(contentsOf:first.0),secondBytes=try Data(contentsOf:second.0),sourceBytes=try Data(contentsOf:source)
        precondition(firstBytes==Data([6]) && secondBytes==Data([4]) && sourceBytes==Data([1]))
        let firstSettings=try Data(contentsOf:first.1)
        precondition(firstSettings==Data([7]))
        let avifSettings=try Data(contentsOf:avif.1)
        precondition(avifSettings==Data([15]))
        _=try ExportPairWriter.publish(source:source,folder:tmp,stem:"test",ext:".avif",image:Data([16]),overwrite:["file":avif.0.lastPathComponent,"sidecar":avif.1.lastPathComponent]){_ in Data([17])}
        let updatedAVIF=try Data(contentsOf:avif.1),unchangedJPEG=try Data(contentsOf:first.1)
        precondition(updatedAVIF==Data([17]) && unchangedJPEG==Data([7]))

        let legacy=tmp.appendingPathComponent("legacy.photolab.json")
        try Data([8]).write(to:legacy)
        let legacySibling=try ExportPairWriter.publish(source:source,folder:tmp,stem:"legacy",ext:".avif",image:Data([9]),overwrite:nil){_ in Data([10])}
        precondition(legacySibling.0.lastPathComponent=="legacy.avif" && legacySibling.1.lastPathComponent=="legacy.avif.sss.json")
        let hiddenLegacy=first.1.deletingLastPathComponent().appendingPathComponent("legacy.photolab.json")
        try Data([18]).write(to:hiddenLegacy)
        let legacyJPEG=try ExportPairWriter.publish(source:source,folder:tmp,stem:"legacy",ext:".jpg",image:Data([19]),overwrite:nil){_ in Data([20])}
        precondition(legacyJPEG.0.lastPathComponent=="legacy.jpg")
        let hiddenLegacyBytes=try Data(contentsOf:hiddenLegacy)
        precondition(hiddenLegacyBytes==Data([18]))
        let legacyBytes=try Data(contentsOf:legacy)
        precondition(legacyBytes==Data([8]))
        let blocker=tmp.appendingPathComponent("blocked",isDirectory:true)
        try fm.createDirectory(at:blocker,withIntermediateDirectories:false)
        try Data([11]).write(to:blocker.appendingPathComponent(".sss"))
        do {
            _=try ExportPairWriter.publish(source:source,folder:blocker,stem:"test",ext:".jpg",image:Data([12]),overwrite:nil){_ in Data([13])}
            preconditionFailure("Non-directory .sss must be rejected")
        } catch {
            precondition(!fm.fileExists(atPath:blocker.appendingPathComponent("test.jpg").path))
        }
        precondition(PerformanceBudget.exportWorkers(jobs:10,cores:8,memory:16*1024*1024*1024)==2)
        precondition(PerformanceBudget.exportWorkers(jobs:10,cores:8,memory:8*1024*1024*1024)==1)
        precondition(PerformanceBudget.exportCPUThreads(workers:2,cores:8)==3)
        let concurrent=BoundedBatch.run(Array(0..<4),workers:2){n in
            try! ExportPairWriter.publish(source:source,folder:tmp,stem:"parallel",ext:".jpg",image:Data([UInt8(n)]),overwrite:nil){_ in Data([9])}
        }
        precondition(Set(concurrent.map{$0.0}).count==4 && Set(concurrent.map{$0.1}).count==4)
        for (n,pair) in concurrent.enumerated(){let payload=try Data(contentsOf:pair.0);precondition(payload==Data([UInt8(n)]))}
        print("Bounded parallel exports and collision-safe publication verified")
        print("Native adjustments, dimensions, available codecs, HDR reconstruction, and export collision/overwrite safety verified")
        if let path=ProcessInfo.processInfo.environment["PHOTO_LAB_TEST_RAW"] {
            try awaitBackground {
            let worker=try Worker(),options=AdvancedSettings.defaults.dictionary,settings=Controls().dictionary
            let miniRequest:[String:Any]=["op":"filmstrip_thumbnail","path":path,"advanced":options,"settings":settings]
            let fastMini=try worker.request(miniRequest)
            var exactRequest=miniRequest;exactRequest["exact_thumbnail"]=true
            let exactMini=try worker.request(exactRequest)
            let fast=(fastMini["raster"] as! CarouselRaster).image,exact=(exactMini["raster"] as! CarouselRaster).image
            precondition(fast.width==exact.width && fast.height==exact.height)
            let fastBytes=fast.dataProvider!.data! as Data,exactBytes=exact.dataProvider!.data! as Data
            precondition(fastBytes.count==exactBytes.count)
            let mse=zip(fastBytes,exactBytes).reduce(0.0){sum,pair in
                let delta=Double(pair.0)-Double(pair.1);return sum+delta*delta
            }/Double(fastBytes.count)
            let psnr=mse==0 ? Double.infinity:10*log10(255*255/mse)
            precondition(psnr>30,"Reduced miniature must stay visually close to exact rendering")
            print("Real RAW miniature reduced development: \(fastMini["reduced_development"]!), PSNR vs exact: \(psnr) dB")
            var custom=options;var customRaw=custom["raw_options"] as! [String:Any];customRaw["raw_ev"]=0.3;custom["raw_options"]=customRaw
            var customRequest=miniRequest;customRequest["advanced"]=custom
            let customMini=try worker.request(customRequest)
            precondition(customMini["reduced_development"] as? Bool==false,"Custom RAW settings must use full development")
            let load=try worker.request(["op":"load","path":path,"advanced":options,"original_options":options["raw_options"]!])
            precondition(load["original_image"] is PreviewBitmap)
            let first=try worker.request(["op":"preview","path":path,"advanced":options,"settings":settings])
            precondition(first["image"] is Data && first["development_cached"] as? Bool==true)
            var edited=settings;edited["exposure"]=0.5
            let second=try worker.request(["op":"preview","path":path,"advanced":options,"settings":edited])
            precondition(second["image"] is Data && second["development_cached"] as? Bool==true)
            precondition(first["image"] as? Data != second["image"] as? Data)
            var changedRAW=options
            var rawOptions=options["raw_options"] as! [String:Any];rawOptions["raw_ev"]=0.56;changedRAW["raw_options"]=rawOptions
            let rawStage=try worker.request(["op":"preview","path":path,"advanced":changedRAW,"settings":settings])
            precondition(rawStage["development_cached"] as? Bool==false)
            let withNeutral=try worker.request(["op":"load","path":path,"advanced":changedRAW,"original_options":options["raw_options"]!])
            let neutralBytes=(withNeutral["original_image"] as! PreviewBitmap).image.dataProvider!.data! as Data
            let initialBytes=(load["original_image"] as! PreviewBitmap).image.dataProvider!.data! as Data
            precondition(withNeutral["original_development_cached"] as? Bool==true && neutralBytes==initialBytes,
                         "An edited RAW can reuse independently developed neutral comparison pixels")
            let activeEdited=try worker.request(["op":"preview","path":path,"advanced":changedRAW,"settings":settings])
            precondition(activeEdited["development_cached"] as? Bool==true && activeEdited["image"] as? Data==rawStage["image"] as? Data,
                         "Reading the neutral cache must not replace the active edited development")
            let estimate=try worker.request(["op":"auto_exposure","path":path,"advanced":changedRAW,"raw_stage":true])
            let initial=try worker.request(["op":"auto_exposure","path":path,"advanced":options,"raw_stage":true])
            precondition(estimate["ev"] as? Double==initial["ev"] as? Double,"RAW metering must ignore an existing RAW exposure")
            print("Creative exposure reused development; RAW exposure required fresh RAW development (\(rawStage["development_ms"] ?? "?") ms)")
            // Restore the neutral cache for the remaining existing tests.
            _=try worker.request(["op":"preview","path":path,"advanced":options,"settings":settings])
            var crop=CropSettings()
            crop.setRect(CGRect(x:0.15,y:0.15,width:0.3,height:0.55))
            var croppedOptions=options;croppedOptions["crop"]=crop.dictionary
            let neutralOptions=options["raw_options"]!
            let cropped=try worker.request(["op":"preview","path":path,"advanced":croppedOptions,"settings":edited,"comparison_options":neutralOptions])
            precondition(cropped["development_cached"] as? Bool==false)
            let sourceWidth=load["width"] as! Int,sourceHeight=load["height"] as! Int
            let (cropWidth,cropHeight)=crop.nativeDimensions(width:sourceWidth,height:sourceHeight)
            let (targetWidth,targetHeight)=NativePipeline.target(cropWidth,cropHeight,options:options["export_options"] as! [String:Any])
            precondition(cropped["target_width"] as? Int==targetWidth && cropped["target_height"] as? Int==targetHeight)
            let again=try worker.request(["op":"preview","path":path,"advanced":croppedOptions,"settings":settings,"comparison_options":neutralOptions])
            precondition(again["development_cached"] as? Bool==true)
            let rawComparison=(cropped["comparison_image"] as! PreviewBitmap).image
            precondition((again["comparison_image"] as! PreviewBitmap).image === rawComparison)
            var changedRaw=croppedOptions
            var rawSettings=options["raw_options"] as! [String:Any];rawSettings["raw_ev"]=0.5;changedRaw["raw_options"]=rawSettings
            let rawEdited=try worker.request(["op":"preview","path":path,"advanced":changedRaw,"settings":settings,"comparison_options":neutralOptions])
            precondition((rawEdited["comparison_image"] as! PreviewBitmap).image === rawComparison,"RAW development edits must not change the original comparison")
            let restored=try worker.request(["op":"preview","path":path,"advanced":options,"settings":settings])
            precondition(restored["development_cached"] as? Bool==true)
            print("Real preview timing: \(second["ms"] ?? "?") ms (encode \(second["encode_ms"] ?? "?") ms), Metal dispatches: \(pl_metal_dispatch_count())")
            var recipe=NativePipeline.preset(settings:settings,advanced:options,baseline:try NativePipeline.loadBaseline())
            recipe["output_selection"]="jpeg_sdr"
            var ro=options["raw_options"] as! [String:Any];ro["auto_bright"]=true;ro["raw_ev"]=0;recipe["raw_options"]=ro
            recipe["auto_exposure"]=["raw":false,"creative":true,"target":0.2,"highlightCeiling":1.5]
            let out=tmp.appendingPathComponent("adaptive-raw-export");try FileManager.default.createDirectory(at:out,withIntermediateDirectories:true)
            let result=try worker.export(URL(fileURLWithPath:path),preset:recipe,folder:out,editor:NSNull())
            let metering=result["auto_exposure"] as! [String:Any]
            precondition(metering["raw_developments"] as? Int==1 && metering["raw_auto_brightness"] as? Bool==true)
            let ev=metering["creative_ev"] as! Double
            let expected=NativePipeline.exposureEV(median:metering["creative_median"] as! Double,peak:metering["creative_peak"] as! Double,target:0.2,highlightCeiling:1.5)
            precondition(ev==expected && result["sizes"] as? [String:Int64] != nil)
            print("Automatic LibRaw brightness and creative exposure verified with one development")
            print("Real LibRaw source, neutral comparison, edited native preview and development reuse verified")
            }
        }
    }
}
