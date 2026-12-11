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
        let arguments=Array(CommandLine.arguments.dropFirst())
        guard arguments.isEmpty || arguments.count==2 else {
            throw NSError(domain:"Benchmark",code:1,userInfo:[NSLocalizedDescriptionKey:"Supply two local RAW or JPEG inputs, or omit both for synthetic JPEGs."])
        }
        let sources:[URL]
        if arguments.isEmpty {
            sources=try (0..<2).map { index in
                let url=folder.appendingPathComponent("synthetic-\(index).jpg")
                let sample=try NativePixels(pl_test_image(6000,4000))
                let image=try NativePipeline.bitmap(sample,gammaEncode:index==0)
                guard let dest=CGImageDestinationCreateWithURL(url as CFURL,UTType.jpeg.identifier as CFString,1,nil) else {fatalError("Fixture destination")}
                CGImageDestinationAddImage(dest,image,[kCGImageDestinationLossyCompressionQuality:0.95] as CFDictionary)
                precondition(CGImageDestinationFinalize(dest))
                return url
            }
        } else {sources=arguments.map{URL(fileURLWithPath:$0).standardizedFileURL}}
        var advanced=AdvancedSettings.defaults
        advanced.outputFormat="jpeg_sdr"
        let defaults=advanced.dictionary
        let neutral=Controls().dictionary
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
        }
        print("Inputs: \(arguments.isEmpty ? "two synthetic 6000x4000 JPEGs":"two local sources"); Metal: \(pl_metal_available()==1)")
        for key in readings.keys.sorted() {
            let values=readings[key]!.sorted()
            print(String(format:"%-24@ median %8.2f ms  min %8.2f  max %8.2f",key as NSString,values[values.count/2],values.first!,values.last!))
            if let digest=digests[key] {print("  SHA256: \(digest)")}
        }
    }
}
