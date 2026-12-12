import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// Native Apple/ISO auxiliary maps from ImageIO containers. Originals are never
/// modified; the HDR rendition is decoded by Core Image, not inferred from SDR.
enum AuxiliaryMapKind:String,CaseIterable,Identifiable {
    case hdr,depth,disparity,portrait,skin,hair,teeth,glasses,sky
    var id:String {rawValue}
    var title:String {
        switch self {
        case .hdr:return "HDR gain map"
        case .depth:return "Depth"
        case .disparity:return "Disparity"
        case .portrait:return "Portrait effects matte"
        case .skin:return "Skin matte"
        case .hair:return "Hair matte"
        case .teeth:return "Teeth matte"
        case .glasses:return "Glasses matte"
        case .sky:return "Sky matte"
        }
    }
    var option:CIImageOption {
        switch self {
        case .hdr:return .auxiliaryHDRGainMap
        case .depth:return .auxiliaryDepth
        case .disparity:return .auxiliaryDisparity
        case .portrait:return .auxiliaryPortraitEffectsMatte
        case .skin:return .auxiliarySemanticSegmentationSkinMatte
        case .hair:return .auxiliarySemanticSegmentationHairMatte
        case .teeth:return .auxiliarySemanticSegmentationTeethMatte
        case .glasses:return .auxiliarySemanticSegmentationGlassesMatte
        case .sky:return .auxiliarySemanticSegmentationSkyMatte
        }
    }
    var imageIOType:CFString {
        switch self {
        case .hdr:return kCGImageAuxiliaryDataTypeHDRGainMap
        case .depth:return kCGImageAuxiliaryDataTypeDepth
        case .disparity:return kCGImageAuxiliaryDataTypeDisparity
        case .portrait:return kCGImageAuxiliaryDataTypePortraitEffectsMatte
        case .skin:return kCGImageAuxiliaryDataTypeSemanticSegmentationSkinMatte
        case .hair:return kCGImageAuxiliaryDataTypeSemanticSegmentationHairMatte
        case .teeth:return kCGImageAuxiliaryDataTypeSemanticSegmentationTeethMatte
        case .glasses:return kCGImageAuxiliaryDataTypeSemanticSegmentationGlassesMatte
        case .sky:return kCGImageAuxiliaryDataTypeSemanticSegmentationSkyMatte
        }
    }
}
enum AuxiliaryImage {
    static let hdrScale:Float=64
    private static let context=CIContext(options:[.workingColorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!,.cacheIntermediates:false,.priorityRequestLow:true])
    static func hasHDR(_ url:URL,source opened:CGImageSource?=nil)->Bool {
        guard let source=opened ?? CGImageSourceCreateWithURL(url as CFURL,nil) else{return false}
        if CGImageSourceCopyAuxiliaryDataInfoAtIndex(source,0,kCGImageAuxiliaryDataTypeHDRGainMap) != nil{return true}
        if CGImageSourceCopyAuxiliaryDataInfoAtIndex(source,0,kCGImageAuxiliaryDataTypeISOGainMap) != nil{return true}
        return CIImage(contentsOf:url,options:[.auxiliaryHDRGainMap:true]) != nil
    }
    /// A map can be present without the calibration needed to reconstruct HDR.
    static func calibratedHDR(_ url:URL,knownMap:Bool?=nil)->CIImage? {
        // PQ/HLG sources may carry a calibrated HDR raster without a gain map.
        let direct=["avif","heic","heif","jxl","exr","hdr","png","tif","tiff"].contains(url.pathExtension.lowercased())
        guard direct || (knownMap ?? hasHDR(url)) else{return nil}
        if let expanded=CIImage(contentsOf:url,options:[.expandToHDR:true,.applyOrientationProperty:true]),expanded.contentHeadroom>1.001{return expanded}
        if let base=CIImage(contentsOf:url,options:[.expandToHDR:false,.applyOrientationProperty:true]),
           let gain=CIImage(contentsOf:url,options:[.auxiliaryHDRGainMap:true,.applyOrientationProperty:true]) {
            let expanded=base.applyingGainMap(gain)
            if expanded.contentHeadroom>1.001{return expanded}
        }
        return nil
    }
    static func available(_ url:URL)->[AuxiliaryMapKind] {
        guard let source=CGImageSourceCreateWithURL(url as CFURL,nil) else{return []}
        return AuxiliaryMapKind.allCases.filter { kind in
            if kind == .hdr {return hasHDR(url,source:source)}
            return CGImageSourceCopyAuxiliaryDataInfoAtIndex(source,0,kind.imageIOType) != nil
        }
    }
    static func fit(_ image:CIImage,width:Int,height:Int)->CIImage {
        let extent=image.extent
        return image.transformed(by:CGAffineTransform(translationX:-extent.minX,y:-extent.minY))
            .transformed(by:CGAffineTransform(scaleX:CGFloat(width)/extent.width,y:CGFloat(height)/extent.height))
    }
    static func decodedPixels(_ url:URL,width:Int,height:Int,hdr:Bool)throws->NativePixels {
        let image=hdr ? calibratedHDR(url):CIImage(contentsOf:url,options:[.expandToHDR:false,.applyOrientationProperty:true])
        return try decodedPixels(image,width:width,height:height,hdr:hdr)
    }
    static func decodedPixels(_ image:CIImage?,width:Int,height:Int,hdr:Bool)throws->NativePixels {
        guard width>=2,height>=2,let image,!image.extent.isEmpty else {
            throw NSError(domain:"PhotoLab.Auxiliary",code:1,userInfo:[NSLocalizedDescriptionKey:"ImageIO could not decode the source rendition"])
        }
        let sample=fit(image,width:width,height:height)
        var rgba=[Float](repeating:0,count:width*height*4)
        rgba.withUnsafeMutableBytes{context.render(sample,toBitmap:$0.baseAddress!,rowBytes:width*16,
            bounds:CGRect(x:0,y:0,width:width,height:height),format:.RGBAf,colorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!)}
        return try rgba.withUnsafeBufferPointer {
            try NativePixels(pl_from_linear_rgba($0.baseAddress,Int32(width),Int32(height),hdr ? hdrScale:1))
        }
    }
    struct Map {
        let width:Int,height:Int
        let nativeWidth:Int,nativeHeight:Int
        let values:[Float]
        private func adjusted(brightness:Double,contrast:Double,invert:Bool)->[UInt8] {
            values.map {v -> UInt8 in
                let n=min(1,max(0,(Double(v)-0.5)*contrast+0.5+brightness))
                return UInt8(((invert ? 1-n:n)*255).rounded())
            }
        }
        func image(brightness:Double=0,contrast:Double=1,invert:Bool=false)->CGImage? {
            let bytes=adjusted(brightness:brightness,contrast:contrast,invert:invert)
            guard let provider=CGDataProvider(data:Data(bytes) as CFData) else{return nil}
            return CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:8,bytesPerRow:width,
                space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGBitmapInfo(rawValue:0),provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent)
        }
        func avif(brightness:Double=0,contrast:Double=1,invert:Bool=false)->Data? {
            let bytes=adjusted(brightness:brightness,contrast:contrast,invert:invert)
            guard bytes.count==width*height else{return nil}
            return try? NativePipeline.data(pl_encode_map_avif(bytes,Int32(width),Int32(height)))
        }
    }
    static func map(_ url:URL,kind:AuxiliaryMapKind,edge:Int=1024)->Map? {
        guard let ci=CIImage(contentsOf:url,options:[kind.option:true,.applyOrientationProperty:true]),!ci.extent.isEmpty else{return nil}
        let nw=Int(ci.extent.width.rounded()),nh=Int(ci.extent.height.rounded())
        guard nw>0,nh>0 else{return nil}
        let scale=edge>0 ? min(1,Double(edge)/Double(max(nw,nh))):1
        let w=max(1,Int((Double(nw)*scale).rounded())),h=max(1,Int((Double(nh)*scale).rounded()))
        var rgba=[Float](repeating:0,count:w*h*4)
        rgba.withUnsafeMutableBytes{context.render(fit(ci,width:w,height:h),toBitmap:$0.baseAddress!,rowBytes:w*16,
            bounds:CGRect(x:0,y:0,width:w,height:h),format:.RGBAf,colorSpace:nil)}
        var values=stride(from:0,to:rgba.count,by:4).map{rgba[$0]}
        // Disparity/depth are physical values, not normalized mattes.
        if kind == .depth || kind == .disparity {
            let finite=values.filter{$0.isFinite}
            let low=finite.min() ?? 0,high=finite.max() ?? 1
            if high>low{values=values.map{$0.isFinite ? ($0-low)/(high-low):0}}
        }
        values=values.map{$0.isFinite ? min(1,max(0,$0)):0}
        return Map(width:w,height:h,nativeWidth:nw,nativeHeight:nh,values:values)
    }
}
