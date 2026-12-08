import Foundation
import CoreImage
import CoreGraphics
import Metal

let args = CommandLine.arguments
guard args.count >= 3 else {
    fputs("usage: compare_hdr_render REFERENCE CANDIDATE...\n",stderr); exit(2)
}
let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
let context = MTLCreateSystemDefaultDevice().map { CIContext(mtlDevice:$0,options:[.workingColorSpace:linear]) } ?? CIContext(options:[.workingColorSpace:linear])
func sample(_ path:String,_ expand:Bool)->(CIImage,[Float],Int,Int) {
    guard let image=CIImage(contentsOf:URL(fileURLWithPath:path),options:[.expandToHDR:expand]) else { fatalError("decode failed: \(path)") }
    let e=image.extent
    let w=1008,h=Int((Double(w)*e.height/e.width).rounded())
    let rect=CGRect(x:0,y:0,width:w,height:h)
    let scaled=image.transformed(by:CGAffineTransform(scaleX:Double(w)/e.width,y:Double(h)/e.height))
    var rgba=[UInt16](repeating:0,count:w*h*4)
    rgba.withUnsafeMutableBytes { p in
        context.render(scaled,toBitmap:p.baseAddress!,rowBytes:w*8,bounds:rect,format:.RGBAh,colorSpace:linear)
    }
    var y=[Float]();y.reserveCapacity(w*h)
    for i in stride(from:0,to:rgba.count,by:4) {
        y.append(0.2126*Float(Float16(bitPattern:rgba[i]))+0.7152*Float(Float16(bitPattern:rgba[i+1]))+0.0722*Float(Float16(bitPattern:rgba[i+2])))
    }
    return (image,y,w,h)
}
func stats(_ x:[Float])->[String:Double] {
    let s=x.sorted(); let n=s.count
    return ["mean":Double(x.reduce(0,+))/Double(n),"p50":Double(s[n/2]),
            "p95":Double(s[Int(Double(n-1)*0.95)]),"p99":Double(s[Int(Double(n-1)*0.99)]),
            "p999":Double(s[Int(Double(n-1)*0.999)]),"max":Double(s[n-1]),
            "above_white_percent":100*Double(x.filter{$0>1}.count)/Double(n)]
}
let (_,ref,w,h)=sample(args[1],true)
let bright=ref.indices.filter{ref[$0]>1}
var rows:[[String:Any]]=[]
for f in args.dropFirst() {
    let (hdr,y,ww,hh)=sample(f,true)
    precondition(w==ww && h==hh)
    let (_,sdr,_,_)=sample(f,false)
    let diff=zip(y,ref).map{$0-$1}
    let brightMean=bright.map{y[$0]}.reduce(0,+)/Float(max(1,bright.count))
    let brightSdr=bright.map{sdr[$0]}.reduce(0,+)/Float(max(1,bright.count))
    let brightRef=bright.map{ref[$0]}.reduce(0,+)/Float(max(1,bright.count))
    let rmse=sqrt(Double(diff.map{$0*$0}.reduce(0,+))/Double(diff.count))
    rows.append(["file":URL(fileURLWithPath:f).lastPathComponent,
                  "headroom":hdr.contentHeadroom,"hdr_luma":stats(y),"sdr_luma":stats(sdr),
                  "reference_bright_region_mean":brightRef,"hdr_bright_region_mean":brightMean,
                  "sdr_bright_region_mean":brightSdr,"hdr_luma_rmse_vs_reference":rmse])
}
let result:[String:Any]=["sample_width":w,"sample_height":h,"results":rows]
print(String(data:try JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]),encoding:.utf8)!)
