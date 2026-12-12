import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CryptoKit
import Darwin

@main struct PreviewBenchmark {
    static func main() throws {
        let fm=FileManager.default
        let folder=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        defer {try? fm.removeItem(at:folder)}
        var arguments=Array(CommandLine.arguments.dropFirst())
        let exportProfile=arguments.first=="--export-profile"
        if exportProfile {arguments.removeFirst()}
        let hdrFixtures=arguments.first=="--hdr-fixtures"
        if hdrFixtures {arguments.removeFirst()}
        guard arguments.isEmpty || (!hdrFixtures && arguments.count==2) else {
            throw NSError(domain:"Benchmark",code:1,userInfo:[NSLocalizedDescriptionKey:"Usage: benchmark-preview.sh [--export-profile] [SOURCE_A SOURCE_B | --hdr-fixtures]"])
        }
        var advanced=AdvancedSettings.defaults
        advanced.outputFormat=hdrFixtures ? "jpeg_hdr":"jpeg_sdr"
        let defaults=advanced.dictionary
        let neutral=Controls().dictionary
        let sources:[URL]
        if arguments.isEmpty {
            sources=try (0..<2).map { index in
                let url=folder.appendingPathComponent("synthetic-\(index).jpg")
                if hdrFixtures {
                    let raw=try NativePixels(pl_test_image(3840,2560))
                    var controls=Controls();controls.exposure=Double(index)*(-0.3)
                    let preset=NativePipeline.preset(settings:controls.dictionary,advanced:defaults,baseline:try NativePipeline.loadBaseline())
                    let styled=try raw.styled(preset,stage:0).styled(preset,stage:1)
                    let (data,_)=try NativePipeline.encode(raw:raw,styled:styled,preset:preset,format:"jpeg_hdr",allowFallback:false)
                    try data.write(to:url)
                    return url
                }
                let sample=try NativePixels(pl_test_image(6000,4000))
                let image=try NativePipeline.bitmap(sample,gammaEncode:index==0)
                guard let dest=CGImageDestinationCreateWithURL(url as CFURL,UTType.jpeg.identifier as CFString,1,nil) else {fatalError("Fixture destination")}
                CGImageDestinationAddImage(dest,image,[kCGImageDestinationLossyCompressionQuality:0.95] as CFDictionary)
                precondition(CGImageDestinationFinalize(dest))
                return url
            }
        } else {sources=arguments.map{URL(fileURLWithPath:$0).standardizedFileURL}}
        if exportProfile {
            try profileExport(sources:sources,folder:folder,options:defaults,settings:neutral)
            return
        }
        let worker=try Worker()
        // Warm shader compilation independently of the measured cold source load.
        _=try NativePixels(pl_test_image(64,64)).resized(32,32)
        var readings:[String:[Double]]=[:],digests:[String:String]=[:]
        func measure(_ label:String,_ job:()throws->[String:Any])throws {
            let start=ProcessInfo.processInfo.systemUptime
            let result=try job()
            readings[label,default:[]].append((ProcessInfo.processInfo.systemUptime-start)*1000)
            var data=result["image"] as? Data
            // Preserve historical PNG digests outside the measured interval.
            if let bitmap=(result["original_image"] ?? result["image"]) as? PreviewBitmap {
                let png=NSMutableData()
                let destination=CGImageDestinationCreateWithData(png,UTType.png.identifier as CFString,1,nil)!
                CGImageDestinationAddImage(destination,bitmap.image,nil)
                precondition(CGImageDestinationFinalize(destination))
                data=png as Data
            }
            if let pixels=(result["display"] as? LiveDisplayFrame)?.image.dataProvider?.data {data=pixels as Data}
            if let data=data {digests[label]=SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()}
        }
        func request(_ op:String,_ source:URL,_ settings:[String:Double]=neutral,_ options:[String:Any]=defaults)throws->[String:Any] {
            try worker.request(["op":op,"path":source.path,"settings":settings,"advanced":options])
        }
        for iteration in 0..<5 {
            let cold=try Worker()
            try measure("cold_load") {try cold.request(["op":"load","path":sources[0].path,"advanced":defaults,"original_options":defaults["raw_options"]!])}
            if arguments.isEmpty {
                try measure("crop_editor") {try cold.request(["op":"crop_preview","path":sources[0].path,"advanced":defaults,"settings":neutral])}
                var crop=advanced,region=CropSettings()
                region.setRect(CGRect(x:0.2,y:0.2,width:0.6,height:0.6))
                crop.crop=region
                try measure("crop_apply") {try cold.request(["op":"live_preview","path":sources[0].path,"advanced":crop.dictionary,"settings":neutral,"comparison_options":defaults["raw_options"]!])}
            }
            _=try request("preview",sources[0])
            var edit=neutral;edit["exposure"]=Double(iteration+1)*0.1
            try measure("live_adjustment") {try request("live_preview",sources[0],edit)}
            var quality=advanced;quality.jpegQuality=45
            try measure("quality_change") {try request("live_preview",sources[0],edit,quality.dictionary)}
            try measure("edited_thumbnail") {try request("filmstrip_thumbnail",sources[1])}
            _=try request("preview",sources[1])
            try measure("return_to_photo") {try request("preview",sources[0],edit)}
            if !NativePipeline.isJPEGSource(sources[0]) {
                var editedRAW=advanced;editedRAW.rawEV=0.5
                try measure("raw_edit_and_neutral") {
                    try cold.request(["op":"load","path":sources[0].path,"advanced":editedRAW.dictionary,"original_options":defaults["raw_options"]!])
                }
            }
        }
        let fixture=hdrFixtures ? "two synthetic 3840x2560 Ultra HDR JPEGs" : "two synthetic 6000x4000 SDR JPEGs"
        print("Inputs: \(arguments.isEmpty ? fixture:"two local sources"); Metal: \(pl_metal_available()==1)")
        for key in readings.keys.sorted() {
            let values=readings[key]!.sorted()
            print(String(format:"%-24@ median %8.2f ms  min %8.2f  max %8.2f",key as NSString,values[values.count/2],values.first!,values.last!))
            if let digest=digests[key] {print("  SHA256: \(digest)")}
        }
    }
    /// Separate an isolated resize (the candidate GPU synchronization
    /// change) from a batch with LibRaw, styling, codecs and publication.
    static func profileExport(sources:[URL],folder:URL,options:[String:Any],settings:[String:Double])throws {
        func digest(_ data:Data)->String {SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()}
        func report(_ name:String,_ samples:[Double]) {
            let times=samples.sorted()
            print(String(format:"%@ median %.2f ms  min %.2f  max %.2f",name,times[times.count/2],times.first!,times.last!))
        }
        func resize()throws {
            let source=try NativePixels(pl_test_image(6000,4000))
            _=try source.resized(1440,960)
            let dispatches=pl_metal_dispatch_count()
            var timings:[Double]=[],hash=""
            for _ in 0..<7 {
                let start=ProcessInfo.processInfo.systemUptime
                let pixels=try source.resized(3840,2560)
                timings.append((ProcessInfo.processInfo.systemUptime-start)*1000)
                hash=digest(try NativePipeline.data(pl_rgb8(pixels.pointer,0)))
            }
            report("24MP_to_4K_resize",timings)
            print("  GPU dispatches: \(pl_metal_dispatch_count()-dispatches); SHA256: \(hash)")
        }
        print("Metal: \(pl_metal_available()==1)")
        try resize()
        let files=sources+sources
        let workers=PerformanceBudget.exportWorkers(jobs:files.count)
        let threads=PerformanceBudget.exportCPUThreads(workers:workers)
        let baseline=try NativePipeline.loadBaseline()
        var timings:[Double]=[],hashes:[String]=[]
        for trial in 0..<3 {
            let exportFolder=folder.appendingPathComponent("batch-\(trial)")
            try FileManager.default.createDirectory(at:exportFolder,withIntermediateDirectories:false)
            let start=ProcessInfo.processInfo.systemUptime
            let results=BoundedBatch.run(files,workers:workers) { source in
                Result {
                    let worker=try Worker(quality:.utility,cpuBudget:threads)
                    let preset=NativePipeline.preset(settings:settings,advanced:options,baseline:baseline,renderedSource:NativePipeline.isJPEGSource(source))
                    let report=try worker.export(source,preset:preset,folder:exportFolder,editor:NSNull())
                    return URL(fileURLWithPath:report["file"] as! String)
                }
            }
            let urls=try results.map{try $0.get()}
            timings.append((ProcessInfo.processInfo.systemUptime-start)*1000)
            hashes=try urls.map{digest(try Data(contentsOf:$0))}
        }
        report("four_photo_4K_export",timings)
        print("  Workers: \(workers), CPU threads per worker: \(threads); SHA256: \(hashes.joined(separator:" "))")
        var usage=rusage()
        if getrusage(RUSAGE_SELF,&usage)==0 {print("  Peak RSS: \(usage.ru_maxrss/1024/1024) MiB")}
    }

}
