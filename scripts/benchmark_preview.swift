import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

@main struct PreviewBenchmark {
    static func main() throws {
        let fm=FileManager.default
        let folder=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        defer {try? fm.removeItem(at:folder)}
        var arguments=Array(CommandLine.arguments.dropFirst())
        let hdrFixtures=arguments.first=="--hdr-fixtures"
        if hdrFixtures {arguments.removeFirst()}
        guard arguments.isEmpty || (!hdrFixtures && arguments.count==2) else {
            throw NSError(domain:"Benchmark",code:1,userInfo:[NSLocalizedDescriptionKey:"Supply two local RAW/JPEG inputs, --hdr-fixtures, or omit arguments for synthetic SDR JPEGs."])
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
        let worker=try Worker()
        // Warm shader compilation independently of the measured cold source load.
        _=try NativePixels(pl_test_image(64,64)).resized(32,32)
        var readings:[String:[Double]]=[:],digests:[String:String]=[:]
        func measure(_ label:String,_ job:()throws->[String:Any])throws {
            let start=ProcessInfo.processInfo.systemUptime
            let result=try job()
            readings[label,default:[]].append((ProcessInfo.processInfo.systemUptime-start)*1000)
            var data=result["image"] as? Data ?? result["original_image"] as? Data
            if let pixels=(result["display"] as? LiveDisplayFrame)?.image.dataProvider?.data {data=pixels as Data}
            if let data=data {digests[label]=SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()}
        }
        func request(_ op:String,_ source:URL,_ settings:[String:Double]=neutral,_ options:[String:Any]=defaults)throws->[String:Any] {
            try worker.request(["op":op,"path":source.path,"settings":settings,"advanced":options])
        }
        for iteration in 0..<5 {
            let cold=try Worker()
            try measure("cold_load") {try cold.request(["op":"load","path":sources[0].path,"advanced":defaults,"original_options":defaults["raw_options"]!])}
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
}
