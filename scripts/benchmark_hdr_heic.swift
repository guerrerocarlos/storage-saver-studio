import Foundation
import CoreImage
import CoreGraphics
import ImageIO
import Metal

// Convert the identical SDR and HDR renditions of an existing gain-map
// JPEG. No new tone map or camera development is introduced.
let args = CommandLine.arguments
guard args.count >= 3 else {
    fputs("usage: benchmark_hdr_heic INPUT_ULTRAHDR_JPEG NEW_OUTPUT_DIR [--variant=adaptive|pq] [QUALITY ...]\n", stderr)
    exit(2)
}
var options=Array(args.dropFirst(3))
var variant="both"
if let first=options.first,first.hasPrefix("--variant=") {
    variant=String(first.dropFirst("--variant=".count));options.removeFirst()
}
guard ["both","adaptive","pq"].contains(variant) else {fatalError("invalid variant")}
let qualities=options.isEmpty ? [0.4] : options.compactMap{Double($0).map{$0/100}}
guard !qualities.isEmpty && qualities.allSatisfy({$0>=0 && $0<=1}) && (options.isEmpty || qualities.count==options.count) else {fatalError("quality must be 0–100")}
let input = URL(fileURLWithPath: args[1])
let out = URL(fileURLWithPath: args[2], isDirectory: true)
guard !FileManager.default.fileExists(atPath: out.path) else {
    fputs("output already exists\n", stderr); exit(2)
}
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: false)
guard let sdr = CIImage(contentsOf: input, options: [.expandToHDR: false]),
      let hdr = CIImage(contentsOf: input, options: [.expandToHDR: true]),
      let srgb = CGColorSpace(name: CGColorSpace.sRGB),
      let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB),
      let pq = CGColorSpace(name: CGColorSpace.itur_2100_PQ) else {
    fatalError("cannot load SDR/HDR representations or color spaces")
}
let context: CIContext
if let gpu = MTLCreateSystemDefaultDevice() {
    context = CIContext(mtlDevice: gpu, options: [.workingColorSpace: linear])
    print("Metal device: \(gpu.name)")
} else {
    context = CIContext(options: [.workingColorSpace: linear])
}
func peak(_ image: CIImage) -> Double {
    let extent = image.extent.integral
    let scaled = image.transformed(by: CGAffineTransform(scaleX: 640/extent.width, y: 640/extent.width))
    let rect = scaled.extent.integral
    let w = Int(rect.width), h = Int(rect.height)
    var data = [UInt16](repeating: 0, count: w*h*4)
    data.withUnsafeMutableBytes { p in
        context.render(scaled, toBitmap: p.baseAddress!, rowBytes: w*8,
                       bounds: rect, format: .RGBAh, colorSpace: linear)
    }
    var m: Float = 0
    for i in stride(from: 0, to: data.count, by: 4) {
        for c in 0..<3 { m = max(m, Float(Float16(bitPattern: data[i+c]))) }
    }
    return Double(m)
}
let sourcePeak = peak(hdr)
print("source dimensions \(Int(hdr.extent.width))x\(Int(hdr.extent.height)) headroom \(hdr.contentHeadroom) peak \(sourcePeak)")
guard sourcePeak > 1.0 else { fatalError("input did not expand to HDR") }
let compression = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
var rows: [[String:Any]] = []
for q in qualities where variant != "pq" {
    let target = out.appendingPathComponent("ADAPTIVE-HDR-Q\(Int((q*100).rounded())).heic")
    let t = CFAbsoluteTimeGetCurrent()
    try context.writeHEIFRepresentation(of: sdr, to: target, format: .RGBA8,
        colorSpace: srgb, options: [compression: q, .hdrImage: hdr])
    let elapsed = CFAbsoluteTimeGetCurrent()-t
    guard let expanded = CIImage(contentsOf: target, options: [.expandToHDR:true]),
          let gain = CIImage(contentsOf: target, options: [.auxiliaryHDRGainMap:true]),
          expanded.extent == hdr.extent else { fatalError("adaptive output missing HDR/gainmap") }
    let p = peak(expanded)
    guard p > 1.0 else { fatalError("adaptive HDR output lacks brighter-than-white pixels") }
    let bytes = try FileManager.default.attributesOfItem(atPath: target.path)[.size] as! NSNumber
    let row: [String:Any] = ["file":target.lastPathComponent,"quality":q,"bytes":bytes,
        "encode_seconds":elapsed,"hdr_peak":p,"headroom":expanded.contentHeadroom,
        "gainmap_width":Int(gain.extent.width),"gainmap_height":Int(gain.extent.height)]
    rows.append(row); print(row)
}
for q in qualities where variant != "adaptive" {
    let target = out.appendingPathComponent("PQ-HDR-10bit-Q\(Int((q*100).rounded())).heic")
    let t = CFAbsoluteTimeGetCurrent()
    try context.writeHEIF10Representation(of: hdr, to: target, colorSpace: pq,
                                          options: [compression:q])
    let elapsed = CFAbsoluteTimeGetCurrent()-t
    guard let expanded = CIImage(contentsOf: target, options: [.expandToHDR:true]),
          expanded.extent == hdr.extent else { fatalError("PQ HDR output not readable") }
    let p = peak(expanded)
    guard p > 1.0 else { fatalError("PQ HDR output lacks brighter-than-white pixels") }
    let bytes = try FileManager.default.attributesOfItem(atPath: target.path)[.size] as! NSNumber
    let row: [String:Any] = ["file":target.lastPathComponent,"quality":q,"bytes":bytes,
        "encode_seconds":elapsed,"hdr_peak":p,"headroom":expanded.contentHeadroom]
    rows.append(row); print(row)
}
let result: [String:Any] = ["width":Int(hdr.extent.width),"height":Int(hdr.extent.height),
    "input_hdr_peak":sourcePeak,"input_headroom":hdr.contentHeadroom,"results":rows]
try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted,.sortedKeys])
    .write(to: out.appendingPathComponent("result.json"))
