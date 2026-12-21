import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Metal

private func nativeFailure(_ message:String)->NSError {
    NSError(domain:"PhotoLab.Native",code:1,userInfo:[NSLocalizedDescriptionKey:message])
}
private func bridgeFailure()->NSError {nativeFailure(String(cString:pl_error()))}
private func jsonData(_ value:[String:Any]) throws ->Data {
    try JSONSerialization.data(withJSONObject:value,options:[.sortedKeys])
}
private func jsonString(_ value:[String:Any]) throws ->String {String(decoding:try jsonData(value),as:UTF8.self)}
private func number(_ d:[String:Any],_ k:String,_ fallback:Double)->Double {(d[k] as? NSNumber)?.doubleValue ?? fallback}
private func integer(_ d:[String:Any],_ k:String,_ fallback:Int)->Int {(d[k] as? NSNumber)?.intValue ?? fallback}
private func dictionary(_ d:[String:Any],_ k:String)->[String:Any] {d[k] as? [String:Any] ?? [:]}
private func milliseconds(_ start:TimeInterval)->Int {Int(((ProcessInfo.processInfo.systemUptime-start)*1000).rounded())}
private var now:TimeInterval {ProcessInfo.processInfo.systemUptime}

final class NativePixels {
    let pointer:OpaquePointer
    init(_ pointer:OpaquePointer?) throws {guard let pointer=pointer else{throw bridgeFailure()};self.pointer=pointer}
    deinit {pl_release(pointer)}
    var width:Int {Int(pl_width(pointer))}
    var height:Int {Int(pl_height(pointer))}
    func resized(_ w:Int,_ h:Int)throws->NativePixels {
        if w==width && h==height{return self}
        return try NativePixels(pl_resize(pointer,Int32(w),Int32(h)))
    }
    func cropped(_ crop:CropSettings,width w:Int,height h:Int)throws->NativePixels {
        let c=crop.sanitized
        if c.isIdentity{return try resized(w,h)}
        let (nativeW,nativeH)=c.nativeDimensions(width:width,height:height)
        let scale=min(1,max(Double(w)/Double(nativeW),Double(h)/Double(nativeH)))
        // Downsample with the existing Lanczos stage before inverse mapping,
        // preserving detail while avoiding a full-size cropped intermediate.
        let input:NativePixels
        if scale<0.85 {
            let (pw,ph)=NativePipeline.fit(width,height,boxWidth:max(2,Int(ceil(Double(width)*scale))),boxHeight:max(2,Int(ceil(Double(height)*scale))))
            input=try resized(pw,ph)
        } else {input=self}
        return try NativePixels(pl_crop_rotate(input.pointer,c.x,c.y,c.width,c.height,c.angle,Int32(c.quarterTurns),Int32(w),Int32(h)))
    }
    func styled(_ preset:[String:Any],stage:Int32)throws->NativePixels {
        let json=try jsonString(preset)
        return try NativePixels(json.withCString{pl_style(pointer,$0,stage)})
    }
}

/// Immutable, display-only pixels carried through the worker response.
struct PreviewBitmap {
    let image:CGImage
}

struct CarouselRaster {
    let image:CGImage
    let original:CGImage?
}

struct LiveDisplayFrame {
    let image:CGImage
    let sdr:CGImage
}

enum NativePipeline {
    static let srgb=CGColorSpace(name:CGColorSpace.sRGB)!
    static let linear=CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!
    static let icc=CGColorSpace(name:CGColorSpace.sRGB)!.copyICCData()! as Data
    private static let metalDisabled=ProcessInfo.processInfo.environment["SSS_DISABLE_METAL"] != nil
    private static let metalDevice=metalDisabled ? nil : MTLCreateSystemDefaultDevice()
    private static func makeContext(background:Bool)->CIContext {
        var options:[CIContextOption:Any]=[.workingColorSpace:linear,.cacheIntermediates:false,.priorityRequestLow:background]
        if metalDisabled {options[.useSoftwareRenderer]=true}
        return metalDevice.map{CIContext(mtlDevice:$0,options:options)} ?? CIContext(options:options)
    }
    private static let interactiveContext=makeContext(background:false)
    private static let backgroundContext=makeContext(background:true)
    static func data(_ b:PLBytes)throws->Data {
        guard let p=b.data,b.size>0 else {pl_free_bytes(b);throw bridgeFailure()}
        return Data(bytesNoCopy:p,count:b.size,deallocator:.custom {pointer,count in
            pl_free_bytes(PLBytes(data:pointer,size:count))
        })
    }
    static func fit(_ w:Int,_ h:Int,boxWidth:Int,boxHeight:Int)->(Int,Int) {
        let scale=min(1,Double(boxWidth)/Double(w),Double(boxHeight)/Double(h))
        func even(_ n:Double,_ cap:Int)->Int {max(2,min(2*Int((n/2).rounded(.toNearestOrEven)),cap/2*2))}
        return (even(Double(w)*scale,min(w,boxWidth)),even(Double(h)*scale,min(h,boxHeight)))
    }
    static func target(_ w:Int,_ h:Int,options:[String:Any])->(Int,Int) {
        let edge=integer(options,"long_edge",3840)
        return fit(w,h,boxWidth:integer(options,"target_width",edge),boxHeight:integer(options,"target_height",edge))
    }
    /// A cropped preview is sampled from developed source pixels, not from
    /// the previous whole-image proxy. Keep full source dimensions separately.
    static func cropSample(_ full:NativePixels,crop:CropSettings,edge:Int)throws->NativePixels {
        let (cw,ch)=crop.nativeDimensions(width:full.width,height:full.height)
        let (w,h)=fit(cw,ch,boxWidth:edge,boxHeight:edge)
        return try full.cropped(crop,width:w,height:h)
    }
    static func meterRawOptions(_ options:[String:Any],rawStage:Bool)->[String:Any] {
        var result=options
        if rawStage {result["raw_ev"]=0.0}
        return result
    }
    static func autoExposure(_ pixels:NativePixels,target:Double=0.18,highlightCeiling:Double=0.98)throws->(ev:Double,median:Double,peak:Double) {
        var ev=0.0,median=0.0,peak=0.0
        guard pl_auto_exposure(pixels.pointer,&ev,&median,&peak)==1 else{throw bridgeFailure()}
        return (exposureEV(median:median,peak:peak,target:target,highlightCeiling:highlightCeiling),median,peak)
    }
    /// Same full-development, fixed-size creative meter used by CLI export.
    /// Called off the main thread when opening a stem-matched batch output.
    static func reopenMeter(_ source:URL,preset:[String:Any])throws->[String:Any] {
        let auto=dictionary(preset,"auto_exposure"),options=dictionary(preset,"raw_options")
        let target=number(auto,"target",0.0325),ceiling=number(auto,"highlightCeiling",1.2)
        guard !PhotoSource.isRendered(source),target.isFinite,ceiling.isFinite,(0.005...0.25).contains(target),(0.8...1.5).contains(ceiling),
              auto["raw"] as? Bool==false,auto["creative"] as? Bool==true else{throw nativeFailure("Invalid adaptive recipe")}
        pl_set_cpu_budget(1);defer{pl_set_cpu_budget(0)}
        let full=try develop(source,options:options,edge:0).0
        let (w,h)=fit(full.width,full.height,boxWidth:768,boxHeight:768)
        let m=try autoExposure(full.resized(w,h),target:target,highlightCeiling:ceiling)
        return ["creative_ev":m.ev,"raw_ev":number(options,"raw_ev",0),"creative_median":m.median,"creative_peak":m.peak]
    }
    static func exposureEV(median:Double,peak:Double,target:Double,highlightCeiling:Double=0.98)->Double {
        guard peak>=0.005,median.isFinite,peak.isFinite,target.isFinite,highlightCeiling.isFinite else{return 0}
        let desired=log2(min(0.25,max(0.005,target))/max(median,0.001))
        let ceiling=log2(min(1.5,max(0.8,highlightCeiling))/max(peak,0.001))
        return (min(2,max(-2,min(desired,ceiling)))*100).rounded()/100
    }
    struct RenderedSource {
        let url:URL
        let imageSource:CGImageSource
        let properties:[String:Any]
        let width:Int
        let height:Int
        let hasGainMap:Bool
        let expanded:CIImage?
        var hasHDR:Bool {hasGainMap || expanded != nil}
    }
    static func renderedSource(_ url:URL)throws->RenderedSource {
        guard let source=CGImageSourceCreateWithURL(url as CFURL,nil),
              let props=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [String:Any],
              let sourceW=props[kCGImagePropertyPixelWidth as String] as? Int,
              let sourceH=props[kCGImagePropertyPixelHeight as String] as? Int,
              sourceW>=2,sourceH>=2 else{throw nativeFailure("Cannot open image")}
        let orientation=props[kCGImagePropertyOrientation as String] as? Int ?? 1
        let (w,h)=(5...8).contains(orientation) ? (sourceH,sourceW):(sourceW,sourceH)
        let hasMap=AuxiliaryImage.hasHDR(url,source:source)
        return RenderedSource(url:url,imageSource:source,properties:props,width:w,height:h,
                              hasGainMap:hasMap,expanded:AuxiliaryImage.calibratedHDR(url,knownMap:hasMap))
    }
    static func developRendered(_ rendered:RenderedSource,edge:Int)throws->(NativePixels,Int,Int) {
        let fullW=rendered.width,fullH=rendered.height
        let limit=edge>0 ? min(edge,max(fullW,fullH)):max(fullW,fullH)
        guard let image=CGImageSourceCreateThumbnailAtIndex(rendered.imageSource,0,[
            kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,
            kCGImageSourceThumbnailMaxPixelSize:limit
        ] as CFDictionary) else{throw nativeFailure("Cannot decode image")}
        let w=image.width,h=image.height
        if rendered.hasHDR {return (try AuxiliaryImage.decodedPixels(rendered.url,width:w,height:h,hdr:false),fullW,fullH)}
        guard let ctx=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:srgb,
                                bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue),let pixels=ctx.data else{throw nativeFailure("Cannot allocate image sample")}
        // Photo exports have no alpha channel. Match the browser's white matte.
        ctx.setFillColor(gray:1,alpha:1)
        ctx.fill(CGRect(x:0,y:0,width:w,height:h))
        ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        return (try NativePixels(pl_from_srgb8(pixels.assumingMemoryBound(to:UInt8.self),Int32(w),Int32(h))),fullW,fullH)
    }
    static func develop(_ url:URL,options:[String:Any],edge:Int)throws->(NativePixels,Int,Int) {
        if PhotoSource.isRendered(url){return try developRendered(renderedSource(url),edge:edge)}
        let text=try jsonString(options)
        var w:Int32=0,h:Int32=0
        let p=try NativePixels(url.path.withCString{path in text.withCString{pl_develop(path,$0,Int32(edge),&w,&h)}})
        return(p,Int(w),Int(h))
    }
    /// Approximate reduced sensor development is restricted to display-only
    /// miniatures with neutral RAW options and compatible Bayer geometry.
    static func developMiniature(_ url:URL,options:[String:Any])throws->(NativePixels,Int,Int,Bool) {
        if !PhotoSource.isRendered(url),try jsonData(options)==jsonData(dictionary(AdvancedSettings.defaults.dictionary,"raw_options")) {
            let text=try jsonString(options)
            var w:Int32=0,h:Int32=0
            let reduced=url.path.withCString{path in text.withCString{pl_develop_miniature(path,$0,384,&w,&h)}}
            if let reduced {
                return (try NativePixels(reduced),Int(w),Int(h),true)
            }
        }
        let (pixels,w,h)=try develop(url,options:options,edge:384)
        return (pixels,w,h,false)
    }
    static func bitmap(_ p:NativePixels,gammaEncode:Bool=false)throws->CGImage {
        let rgb=try data(pl_rgb8(p.pointer,gammaEncode ? 1:0))
        guard let provider=CGDataProvider(data:rgb as CFData),
              let image=CGImage(width:p.width,height:p.height,bitsPerComponent:8,bitsPerPixel:24,bytesPerRow:p.width*3,space:srgb,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.none.rawValue),provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent) else{throw nativeFailure("Cannot create original proxy")}
        return image
    }
    /// Decode the exact compressed proxy bytes, not the pre-encode pixels.
    /// Request an actual SDR base and a genuine HDR rendition separately.
    static func decodeEncodedPreview(_ data:Data,format:String)throws->LiveDisplayFrame {
        guard let source=CGImageSourceCreateWithData(data as CFData,nil),
              let sdr=CGImageSourceCreateImageAtIndex(source,0,[
                kCGImageSourceShouldCacheImmediately:true,
                kCGImageSourceDecodeRequest:kCGImageSourceDecodeToSDR
              ] as CFDictionary) else{throw nativeFailure("Cannot decode encoded preview")}
        let hdr=["jpeg_hdr","avif_pq"].contains(format)
        if !hdr {return .init(image:sdr,sdr:sdr)}
        guard let expanded=CGImageSourceCreateImageAtIndex(source,0,[
            kCGImageSourceShouldCacheImmediately:true,
            kCGImageSourceDecodeRequest:kCGImageSourceDecodeToHDR
        ] as CFDictionary),expanded.width==sdr.width,expanded.height==sdr.height else {
            throw nativeFailure("Cannot decode HDR encoded preview")
        }
        return .init(image:expanded,sdr:sdr)
    }
    /// Extract only an existing embedded preview; never wait for RAW development.
    static func embeddedThumbnailBitmap(_ url:URL)->CGImage? {
        let source:CGImageSource?
        if PhotoSource.isRendered(url) {source=CGImageSourceCreateWithURL(url as CFURL,nil)}
        else if let embedded=try? data(url.path.withCString{pl_thumbnail($0)}) {
            source=CGImageSourceCreateWithData(embedded as CFData,nil)
        } else {source=nil}
        if let source=source,let image=CGImageSourceCreateThumbnailAtIndex(source,0,[
            kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,
            kCGImageSourceThumbnailMaxPixelSize:384,kCGImageSourceShouldCacheImmediately:true,
            kCGImageSourceDecodeRequest:kCGImageSourceDecodeToSDR] as CFDictionary) {return image}
        return nil
    }
    static func thumbnailBitmap(_ url:URL,options:[String:Any])throws->CGImage {
        if let image=embeddedThumbnailBitmap(url) {return image}
        return try bitmap(develop(url,options:options,edge:384).0,gammaEncode:true)
    }
    static func thumbnail(_ url:URL,options:[String:Any])throws->Data {
        let image=try thumbnailBitmap(url,options:options)
        let out=NSMutableData()
        guard let dest=CGImageDestinationCreateWithData(out,UTType.png.identifier as CFString,1,nil) else{throw nativeFailure("Cannot encode thumbnail")}
        CGImageDestinationAddImage(dest,image,nil)
        guard CGImageDestinationFinalize(dest) else{throw nativeFailure("Cannot encode thumbnail")}
        return out as Data
    }
    /// Preserve capture facts and descriptive metadata, not properties that
    /// describe the source's pixel encoding, RAW layout or old edit geometry.
    static func captureProperties(_ url:URL,opened:RenderedSource?=nil,raw:[String:Any]=[:])->[String:Any] {
        let source=opened?.imageSource ?? CGImageSourceCreateWithURL(url as CFURL,nil)
        let original=opened?.properties ?? source.flatMap {
            CGImageSourceCopyPropertiesAtIndex($0,0,nil) as? [String:Any]
        } ?? [:]
        var metadata:[String:Any]=[kCGImagePropertyOrientation as String:1]
        let tiffNames:Set<String>=["Make","Model","Artist","Copyright","DateTime","ImageDescription","DocumentName","Software",
                                  "XResolution","YResolution","ResolutionUnit"]
        let exifNames:Set<String>=[
            "DateTimeOriginal","DateTimeDigitized","SubsecTime","SubsecTimeOriginal","SubsecTimeDigitized",
            "OffsetTime","OffsetTimeOriginal","OffsetTimeDigitized",
            "LensMake","LensModel","LensSpecification","LensSerialNumber","BodySerialNumber","CameraOwnerName",
            "FocalLength","FocalLenIn35mmFilm","FNumber","ApertureValue","MaxApertureValue",
            "ExposureTime","ShutterSpeedValue","ExposureBiasValue","ExposureProgram","ExposureMode",
            "ISOSpeedRatings","ISOSpeed","PhotographicSensitivity","SensitivityType","RecommendedExposureIndex",
            "StandardOutputSensitivity","ISOSpeedLatitudeyyy","ISOSpeedLatitudezzz",
            "BrightnessValue","MeteringMode","LightSource","Flash","FlashEnergy","WhiteBalance",
            "SubjectDistance","SubjectDistRange","DigitalZoomRatio","SceneCaptureType","SceneType","FileSource",
            "SensingMethod","FocalPlaneXResolution","FocalPlaneYResolution","FocalPlaneResolutionUnit",
            "ExposureIndex","GainControl","Contrast","Saturation","Sharpness",
            "UserComment","ImageUniqueID","SpectralSensitivity","Temperature","Humidity","Pressure",
            "WaterDepth","Acceleration","CameraElevationAngle","CompositeImage",
            "SourceImageNumberOfCompositeImage","SourceExposureTimesOfCompositeImage","CustomRendered"
        ]
        var tiff=dictionary(original,kCGImagePropertyTIFFDictionary as String).filter{tiffNames.contains($0.key)}
        var capture=dictionary(original,kCGImagePropertyExifDictionary as String).filter{exifNames.contains($0.key)}
        let aux=dictionary(original,kCGImagePropertyExifAuxDictionary as String)
        // Some camera RAW readers expose serial and lens data only as
        // ExifAux. Map into standardized EXIF tags when the primary tag is absent.
        for (target,candidates) in [("BodySerialNumber",["BodySerialNumber","SerialNumber"]),
                                    ("LensSerialNumber",["LensSerialNumber"]),
                                    ("LensModel",["LensModel","Lens"]),("LensMake",["LensMake"]),
                                    ("CameraOwnerName",["CameraOwnerName","OwnerName"])] {
            if capture[target]==nil {
                let value:String?=candidates.compactMap{aux[$0] as? String}.first
                if let value=value {capture[target]=value}
            }
        }
        if capture["LensSpecification"]==nil,let info=aux["LensInfo"] as? [NSNumber],info.count==4 {
            capture["LensSpecification"]=info
        }
        if capture["ISOSpeedRatings"]==nil,let iso=(capture["ISOSpeed"] ?? capture["PhotographicSensitivity"]) as? NSNumber {
            capture["ISOSpeedRatings"]=[iso]
        }
        // Descriptive IPTC fields have safe equivalents in TIFF/EXIF. Do
        // not copy source XMP packets (especially gain-map/edit namespaces).
        let iptc=dictionary(original,kCGImagePropertyIPTCDictionary as String)
        if tiff["ImageDescription"]==nil {tiff["ImageDescription"]=iptc["Caption/Abstract"]}
        if tiff["Copyright"]==nil {tiff["Copyright"]=iptc["CopyrightNotice"]}
        if tiff["Artist"]==nil {
            tiff["Artist"]=(iptc["Byline"] as? [String])?.joined(separator:", ") ?? iptc["Byline"] as? String
        }
        func supplement(_ fields:inout [String:Any],_ key:CFString) {
            for (name,value) in dictionary(raw,key as String) {
                guard let text=value as? String,!text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                      (fields[name] as? String ?? "").isEmpty else{continue}
                fields[name]=text
            }
        }
        supplement(&tiff,kCGImagePropertyTIFFDictionary)
        supplement(&capture,kCGImagePropertyExifDictionary)
        if !tiff.isEmpty {metadata[kCGImagePropertyTIFFDictionary as String]=tiff}
        if !capture.isEmpty {metadata[kCGImagePropertyExifDictionary as String]=capture}
        let gpsKey=kCGImagePropertyGPSDictionary as String
        let gps=dictionary(original,gpsKey).merging(dictionary(raw,gpsKey)){original,_ in original}
        if !gps.isEmpty {metadata[gpsKey]=gps}
        let ext=url.pathExtension.lowercased()
        var supplemental=raw
        if raw.isEmpty,["jpg","jpeg","avif"].contains(ext) {
            supplemental=pl_rendered_properties(url.path,ext=="avif" ? 1:0) as? [String:Any] ?? [:]
        }
        metadata["Entries"]=supplemental["Entries"]
        let sources=metadataPackets(supplemental["XMP"] as? Data,source:source)
        metadata["XMP"]=descriptiveXMP(sources)
        metadata["SourceDates"]=OriginalDates.fields(for:url,exif:dictionary(original,kCGImagePropertyExifDictionary as String),
            entries:supplemental["Entries"] as? [Int:Data] ?? [:],packets:sources)
        return metadata
    }

    // Rebuild a descriptive packet. In particular, never transfer the RAW's
    // development instructions, embedded previews, orientation or gain maps.
    private static func metadataPackets(_ embedded:Data?,source:CGImageSource?)->[CGImageMetadata] {
        let packet=embedded.flatMap { data -> CGImageMetadata? in
            // Give ImageIO the same bare XML for JPEG (xpacket wrapper),
            // Ultra HDR (extra whitespace), ExifTool and AVIF. Otherwise
            // fallback image metadata can substitute TIFF artist/copyright.
            let header=String(decoding:data.prefix(2048),as:UTF8.self)
            if let match=header.range(of:#"<x:xmpmeta\s+xmlns:x\s*=\s*['"]adobe:ns:meta/['"]"#,options:.regularExpression),
               let start=data.range(of:Data(header[match].utf8)),
               let end=data.range(of:Data("</x:xmpmeta>".utf8),options:.backwards),
               start.upperBound<=end.lowerBound {
                var xml=Data(#"<x:xmpmeta xmlns:x="adobe:ns:meta/""#.utf8)
                xml.append(data[start.upperBound..<end.upperBound])
                if let parsed=CGImageMetadataCreateFromXMPData(xml as CFData) {return parsed}
            }
            return CGImageMetadataCreateFromXMPData(data as CFData)
        }
        let image=source.flatMap{CGImageSourceCopyMetadataAtIndex($0,0,nil)}
        return [packet,image].compactMap{$0}
    }
    private static func descriptiveXMP(_ sources:[CGImageMetadata])->Data? {
        guard !sources.isEmpty else{return nil}
        let dest=CGImageMetadataCreateMutable()
        let paths=[
            "xmp:Rating","xmp:Label","dc:title","dc:description","dc:creator","dc:rights","dc:subject",
            "dc:contributor","dc:publisher","dc:language","dc:source","dc:identifier","dc:coverage",
            "photoshop:Headline","photoshop:Credit","photoshop:Source","photoshop:Instructions",
            "photoshop:AuthorsPosition","photoshop:CaptionWriter","photoshop:City","photoshop:State",
            "photoshop:Country","photoshop:Category","photoshop:SupplementalCategories","photoshop:Urgency",
            "photoshop:TransmissionReference","Iptc4xmpCore:Location","Iptc4xmpCore:CountryCode",
            "Iptc4xmpCore:SubjectCode","Iptc4xmpCore:IntellectualGenre","xmpRights:Marked",
            "xmpRights:WebStatement","xmpRights:UsageTerms","xmpRights:Owner","lr:hierarchicalSubject"
        ]
        for path in paths {
            for source in sources {
                guard let tag=CGImageMetadataCopyTagWithPath(source,nil,path as CFString),
                      let ns=CGImageMetadataTagCopyNamespace(tag),let prefix=CGImageMetadataTagCopyPrefix(tag) else{continue}
                CGImageMetadataRegisterNamespaceForPrefix(dest,ns,prefix,nil)
                if CGImageMetadataSetTagWithPath(dest,nil,path as CFString,tag){break}
            }
        }
        return CGImageMetadataCreateXMPData(dest,nil) as Data?
    }
    private static func outputMetadata(_ properties:[String:Any],width:Int,height:Int)->[String:Any] {
        guard !properties.isEmpty else{return [:]}
        var result=properties
        result[kCGImagePropertyOrientation as String]=1
        var exif=dictionary(result,kCGImagePropertyExifDictionary as String)
        exif["PixelXDimension"]=width;exif["PixelYDimension"]=height
        result[kCGImagePropertyExifDictionary as String]=exif
        return result
    }
    /// ImageIO overwrites EXIF dimensions with the placeholder raster's 1×1
    /// dimensions. Fix the generated TIFF's geometry in-place, leaving its
    /// byte order, offsets, capture metadata and the actual encoded pixels intact.
    static func finalizeEXIF(_ payload:Data,width:Int,height:Int,entries:[Int:Data],jpeg:Bool,comment:String?)->Data {
        var bytes=[UInt8](payload)
        let base=6
        guard bytes.count>=14,Array(bytes.prefix(base))==[69,120,105,102,0,0],
              width>0,height>0,width<=Int(UInt32.max),height<=Int(UInt32.max) else{return payload}
        let little=bytes[base]==73 && bytes[base+1]==73
        guard little || (bytes[base]==77 && bytes[base+1]==77) else{return payload}
        func read(_ offset:Int,_ count:Int)->UInt32? {
            guard offset>=base,offset<=bytes.count-count else{return nil}
            var value:UInt32=0
            for i in 0..<count {
                let shift=little ? i*8:(count-1-i)*8
                value |= UInt32(bytes[offset+i]) << shift
            }
            return value
        }
        func write(_ value:UInt32,_ offset:Int,_ count:Int) {
            guard offset>=base,offset<=bytes.count-count else{return}
            for i in 0..<count {
                let shift=little ? i*8:(count-1-i)*8
                bytes[offset+i]=UInt8(truncatingIfNeeded:value >> shift)
            }
        }
        guard read(base+2,2)==42,let first=read(base+4,4) else{return payload}
        var pointer:Int?
        func patchIFD(_ relative:UInt32,exif:Bool)->UInt32? {
            let offset=base+Int(relative)
            guard let count=read(offset,2),Int(count)<=(bytes.count-offset-2)/12 else{return nil}
            var child:UInt32?
            for i in 0..<Int(count) {
                let entry=offset+2+i*12
                guard let tag=read(entry,2),let type=read(entry+2,2),read(entry+4,4)==1 else{continue}
                if !exif,tag==0x8769,type==4 {pointer=entry+8;child=read(entry+8,4);continue}
                let value:UInt32
                switch tag {
                case 0x0100 where !exif,0xA002 where exif:value=UInt32(width)
                case 0x0101 where !exif,0xA003 where exif:value=UInt32(height)
                default:continue
                }
                if type==4 {write(value,entry+8,4)}
                else if type==3 {
                    if value<=UInt16.max {write(value,entry+8,2)}
                    else {write(4,entry+2,2);write(value,entry+8,4)}
                }
            }
            return child
        }
        guard let exifIFD=patchIFD(first,exif:false) else{return Data(bytes)}
        _=patchIFD(exifIFD,exif:true)
        // Preserve exact RAW fractions and fields ImageIO omits. Append a
        // sorted EXIF directory so existing TIFF and GPS offsets stay valid.
        let sizes:[UInt8:Int]=[2:1,3:2,4:4,5:8,7:1,10:8]
        func merge(_ directory:UInt32,pointer:Int,entries:[Int:Data]) {
            let offset=base+Int(directory)
            guard !entries.isEmpty,let count=read(offset,2),
                  offset+6+12*Int(count)<=bytes.count else{return}
            var existing=[Int:Int]()
            for i in 0..<Int(count) {
                let pos=offset+2+12*i
                if let tag=read(pos,2){existing[Int(tag)]=pos}
            }
            let entries=entries.filter { tag,raw in
                guard (0...65535).contains(tag),let type=raw.first,let size=sizes[type] else{return false}
                return raw.count>1 && (raw.count-1).isMultiple(of:size)
            }
            let tags=Set(existing.keys).union(entries.keys).sorted()
            let start=(bytes.count+1) & ~1
            let end=start+6+12*tags.count
            let maxSize=end+entries.values.reduce(0){$0+$1.count+1}
            guard maxSize<=65533 else{return}
            bytes.append(contentsOf:repeatElement(0,count:end-bytes.count))
            write(UInt32(start-base),pointer,4)
            write(UInt32(tags.count),start,2)
            for (i,tag) in tags.enumerated() {
                let pos=start+2+12*i
                guard let raw=entries[tag],let type=raw.first else{
                    if let old=existing[tag] {bytes.replaceSubrange(pos..<pos+12,with:bytes[old..<old+12])}
                    continue
                }
                let size=sizes[type]!
                let unit=min(size,4)
                var value=Array(raw.dropFirst())
                if little && unit>1 {
                    for j in stride(from:0,to:value.count,by:unit){value[j..<j+unit].reverse()}
                }
                write(UInt32(tag),pos,2)
                write(UInt32(type),pos+2,2)
                write(UInt32(value.count/size),pos+4,4)
                if value.count<=4 {bytes.replaceSubrange(pos+8..<pos+8+value.count,with:value)}
                else {
                    write(UInt32(bytes.count-base),pos+8,4)
                    bytes+=value
                    if !bytes.count.isMultiple(of:2){bytes.append(0)}
                }
            }
        }
        var fields=entries
        if let comment {
            // ImageIO's EXIF writer substitutes '?' for non-ASCII text. Write
            // UserComment (UNDEFINED) with its standard eight-byte charset ID.
            let ascii=comment.utf8.allSatisfy{$0<128}
            let encoding:String.Encoding=ascii ? .ascii:(little ? .utf16LittleEndian:.utf16BigEndian)
            guard let text=comment.data(using:encoding) else{return Data()}
            let charset=ascii ? "ASCII\0\0\0":"UNICODE\0"
            fields[0x9286]=Data([7])+Data(charset.utf8)+text
        }
        let initialCount=bytes.count
        if let pointer {merge(exifIFD,pointer:pointer,entries:fields)}
        if comment != nil && bytes.count==initialCount {return Data()}
        // libjpeg uses centered chroma. ImageIO omits this tag on its own.
        if jpeg {merge(first,pointer:base+4,entries:[0x0213:Data([3,0,1])])}
        return Data(bytes)
    }
    /// Serialize capture metadata into a compact EXIF APP1 payload for the
    /// native JPEG and AVIF encoders without generating another full-size raster.
    static func exif(_ properties:[String:Any],width:Int,height:Int,format:String,comment:String?=nil)->Data {
        guard !properties.isEmpty,let provider=CGDataProvider(data:Data([0,0,0]) as CFData),
              let im=CGImage(width:1,height:1,bitsPerComponent:8,bitsPerPixel:24,bytesPerRow:3,space:srgb,bitmapInfo:CGBitmapInfo(rawValue:0),provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent) else{return Data()}
        let out=NSMutableData()
        guard let dest=CGImageDestinationCreateWithData(out,UTType.jpeg.identifier as CFString,1,nil) else{return Data()}
        var imageProperties=properties
        let jpeg=format.hasPrefix("jpeg")
        var tags=dictionary(properties,kCGImagePropertyExifDictionary as String)
        if comment != nil {tags.removeValue(forKey:"UserComment")}
        if jpeg {tags["ComponentsConfiguration"]=[1,2,3,0]}
        tags["ColorSpace"]=format=="avif_pq" ? 65535 : 1
        imageProperties[kCGImagePropertyExifDictionary as String]=tags
        imageProperties.removeValue(forKey:"Entries")
        imageProperties.removeValue(forKey:"XMP")
        imageProperties.removeValue(forKey:"SourceDates")
        CGImageDestinationAddImage(dest,im,imageProperties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else{return Data()}
        let b=[UInt8](out as Data);var i=2
        while i+4<b.count,b[i]==255,b[i+1] != 218 {
            let n=Int(b[i+2])*256+Int(b[i+3])
            guard n>=2,i+2+n<=b.count else{break}
            if b[i+1]==225,n>=8,Array(b[i+4..<i+10])==[69,120,105,102,0,0] {
                return finalizeEXIF(Data(b[i+4..<i+2+n]),width:width,height:height,
                                    entries:properties["Entries"] as? [Int:Data] ?? [:],jpeg:jpeg,comment:comment)
            }
            i+=2+n
        }
        return Data()
    }
    // Operate only on Studio's freshly encoded JPEG. Ultra HDR already has
    // a primary XMP packet, so merge descriptions without adding a second one.
    static func jpegWithXMP(_ jpeg:Data,_ packet:Data,hdr:Bool)->Data {
        let signature=Data("http://ns.adobe.com/xap/1.0/\0".utf8)
        guard !packet.isEmpty,packet.count+signature.count+2<=65535,jpeg.starts(with:[0xff,0xd8]) else{return jpeg}
        var pos=2,insert=2
        var xmp:Range<Int>?,mpf:Range<Int>?
        while pos+4<=jpeg.count,jpeg[pos]==255,jpeg[pos+1] != 218 {
            let length=Int(jpeg[pos+2])*256+Int(jpeg[pos+3])
            guard length>=2,pos+2+length<=jpeg.count else{return jpeg}
            let body=pos+4..<pos+2+length
            if jpeg[pos+1]==0xe1 && jpeg[body].starts(with:signature){xmp=body}
            if jpeg[pos+1]==0xe2 && jpeg[body].starts(with:Data("MPF\0MM\0*".utf8)){mpf=body}
            if jpeg[pos+1]==0xe0 || jpeg[pos+1]==0xe1 {insert=body.upperBound}
            pos=body.upperBound
        }
        let begin=Data("<?xpacket begin=\"\u{FEFF}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n".utf8)
        let finish=Data("\n<?xpacket end=\"w\"?>".utf8)
        var output=jpeg
        if !hdr {
            let xmpBody=signature+begin+packet+finish
            let n=xmpBody.count+2
            guard n<=65535 else{return jpeg}
            let segment=Data([255,225,UInt8(n>>8),UInt8(n&255)])+xmpBody
            output.insert(contentsOf:segment,at:insert)
            return output
        }
        guard let xmp,let mpf,xmp.upperBound<=mpf.lowerBound,
              let start=packet.range(of:Data("<rdf:Description".utf8)),
              let end=packet.range(of:Data("</rdf:RDF>".utf8)),start.lowerBound<end.lowerBound,
              let anchor=jpeg.range(of:Data("</rdf:RDF>".utf8),in:xmp) else{return jpeg}
        var body=jpeg.subdata(in:xmp.lowerBound+signature.count..<xmp.upperBound)
        body.insert(contentsOf:packet[start.lowerBound..<end.lowerBound],at:anchor.lowerBound-xmp.lowerBound-signature.count)
        let replacement=signature+begin+body+finish
        let delta=replacement.count-xmp.count
        let n=replacement.count+2
        // The pinned libultrahdr encoder writes a two-image, big-endian
        // MP index. Both the MP header and gain map move by the same amount.
        // Only the first image's byte count changes. Verify the layout first.
        let tiff=mpf.lowerBound+4
        func uint(_ p:Int)->Int {jpeg[p..<p+4].reduce(0){($0<<8)+Int($1)}}
        guard n<=65535,mpf.count>=86,uint(tiff+4)==8,uint(tiff+34)==0xb0020007,
              uint(tiff+42)==50 else{return jpeg}
        let size=tiff+54,primary=uint(size)
        guard tiff+uint(size+20)==primary,primary+uint(size+16)==jpeg.count,
              primary+delta<=UInt32.max else{return jpeg}
        output[xmp.lowerBound-2]=UInt8(n>>8)
        output[xmp.lowerBound-1]=UInt8(n&255)
        for i in 0..<4 {output[size+i]=UInt8(truncatingIfNeeded:(primary+delta)>>(24-8*i))}
        output.replaceSubrange(xmp,with:replacement)
        return output
    }
    static func encode(raw:NativePixels,styled:NativePixels,preset:[String:Any],format:String,metadata:[String:Any]=[:],sourceHDR:NativePixels?=nil,recipe:[String:Any]?=nil)throws->(Data,String) {
        guard ["jpeg_sdr","jpeg_hdr","avif_sdr","avif_pq"].contains(format) else{throw nativeFailure("Invalid output format")}
        let properties=outputMetadata(metadata,width:styled.width,height:styled.height)
        let note=dictionary(properties,kCGImagePropertyExifDictionary as String)["UserComment"] as? String ?? ""
        let comment=recipe.map{EmbeddedRecipe.userComment(note,document:$0,sourceHDR:sourceHDR != nil)}
        var payload=exif(properties,width:styled.width,height:styled.height,format:format,comment:comment)
        // The intermediate EXIF writer uses JPEG APP1 even for AVIF. Prioritize
        // the original capture metadata if the packet is near its size limit.
        if recipe != nil && (payload.isEmpty || payload.count>60*1024) {
            payload=exif(properties,width:styled.width,height:styled.height,format:format)
        }
        let text=try jsonString(preset)
        let packet=metadata["XMP"] as? Data ?? Data()
        let base=try data(text.withCString{p in format.withCString{f in icc.withUnsafeBytes{ic in payload.withUnsafeBytes{ex in packet.withUnsafeBytes{xm in
            if let hdr=sourceHDR {return pl_encode_preserved_hdr(raw.pointer,styled.pointer,hdr.pointer,p,f,ic.baseAddress,ic.count,ex.baseAddress,ex.count,xm.baseAddress,xm.count)}
            return pl_encode(raw.pointer,styled.pointer,p,f,ic.baseAddress,ic.count,ex.baseAddress,ex.count,xm.baseAddress,xm.count)
        }}}}})
        guard format.hasPrefix("jpeg"),!packet.isEmpty else{return (base,format)}
        let output=jpegWithXMP(base,packet,hdr:format=="jpeg_hdr")
        guard output.count>base.count else{throw nativeFailure("Could not write JPEG metadata.")}
        return (output,format)
    }

    static func preset(settings:[String:Any],advanced:[String:Any],baseline:[String:Any],renderedSource:Bool=false)->[String:Any] {
        var p=baseline
        p["name"]="photo-lab-custom"
        // Compile the effective section values into the portable recipe;
        // editor snapshots retain the original values for re-enabling.
        let lightEnabled=advanced["adjustment_light_enabled"] as? Bool ?? true
        let colorEnabled=advanced["adjustment_color_enabled"] as? Bool ?? true
        p["slider_approximation"]=["saturation_response":colorEnabled ? number(settings,"saturation",0)/0.16:0.0,"vibrance_response":colorEnabled ? number(settings,"vibrance",0)/0.26:0.0]
        p["live_light"]=Dictionary(uniqueKeysWithValues:["exposure","contrast","highlights","shadows","warmth","tint"].map{key in
            (key,(key=="warmth" || key=="tint" ? colorEnabled:lightEnabled) ? number(settings,key,0):0.0)
        })
        p["hdr_strength"]=number(settings,"hdr",1)
        if advanced["baseline_profile"] as? String=="default" {
            p["tone_out"]=p["tone_in"];p["color_coefficients"]=Array(repeating:[0.0,0.0,0.0],count:13)
            p["name"]="photo-lab-default"
            if renderedSource {p.removeValue(forKey:"chroma_refinement")}
        }
        for key in ["tone_in","tone_out","tone_bezier","tone_strength","color_strength","residual_limit","color_coefficients","raw_options","hdr_options","hue_adjustments","detail_options","export_options","output_selection","crop"] {
            if let value=advanced[key]{p[key]=value}
        }
        if let coefficients=advanced["coefficients"]{p["color_coefficients"]=coefficients}
        return p
    }
    static func preserveJPEG(_ preset:[String:Any],source:URL,forceSDR:Bool=false)->[String:Any] {
        var p=preset
        p["tone_out"]=p["tone_in"];p["color_coefficients"]=Array(repeating:[0.0,0.0,0.0],count:13)
        for key in ["tone_bezier","chroma_refinement","hue_adjustments","detail_options","slider_approximation","live_light","crop","raw_options","auto_exposure"]{p.removeValue(forKey:key)}
        p["name"]="jpeg-preserve-appearance"
        p["hdr_strength"]=1.0
        let hdr = !forceSDR && AuxiliaryImage.hasHDR(source),format=AdvancedSettings.outputName(p["output_selection"] as? String ?? "jpeg_hdr")
        if format.hasPrefix("avif"){p["output_selection"]=hdr ? "avif_pq":"avif_sdr"}else{p["output_selection"]=hdr ? "jpeg_hdr":"jpeg_sdr"}
        return p
    }
    static func loadBaseline()throws->[String:Any] {
        let packaged=URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/manual-look-v1-experimental.json")
        let url=Bundle.main.url(forResource:"manual-look-v1-experimental",withExtension:"json") ?? ProcessInfo.processInfo.environment["PHOTO_LAB_PROFILE"].map{URL(fileURLWithPath:$0)} ?? packaged
        guard let value=try JSONSerialization.jsonObject(with:Data(contentsOf:url)) as? [String:Any] else{throw nativeFailure("Invalid learned baseline")}
        return value
    }
}

/// One instance per existing dedicated serial preview/export/thumbnail queue.
/// No subprocesses, JSON-lines transport, or interpreter.
enum PerformanceBudget {
    static func exportWorkers(jobs:Int,cores:Int=ProcessInfo.processInfo.activeProcessorCount,memory:UInt64=ProcessInfo.processInfo.physicalMemory)->Int {
        // RAW development holds full-resolution sensor and working buffers.
        // Budget at least 8 GiB per concurrent RAW; leave CPU headroom for the viewer.
        max(1,min(jobs,4,max(1,cores/4),max(1,Int(memory/(8*1024*1024*1024)))))
    }
    static func exportCPUThreads(workers:Int,cores:Int=ProcessInfo.processInfo.activeProcessorCount)->Int {
        max(1,(cores-max(1,cores/4))/max(1,workers))
    }
}

/// The coordinator waits off the main thread. Each operation gets its own
/// native engine and a bounded CPU budget; results retain the drop order.
enum BoundedBatch {
    private final class Results<T>: @unchecked Sendable {
        let lock=NSLock()
        var values:[T?]
        init(count:Int){values=Array(repeating:nil,count:count)}
        func store(_ value:T,at index:Int){lock.lock();values[index]=value;lock.unlock()}
    }
    static func run<Input,Output>(_ items:[Input],workers:Int,work:@escaping(Input)->Output)->[Output] {
        guard !items.isEmpty else{return []}
        let queue=OperationQueue();queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount=max(1,workers)
        let results=Results<Output>(count:items.count)
        for (index,item) in items.enumerated() {
            queue.addOperation{autoreleasepool{results.store(work(item),at:index)}}
        }
        queue.waitUntilAllOperationsAreFinished()
        return results.values.compactMap{$0}
    }
}

final class Worker {
    private let baseline:[String:Any]
    private let cpuBudget:Int
    private var source:URL?
    private var raw:NativePixels?
    private var sourceHDR:NativePixels?
    private var sourceHasUncalibratedHDR=false
    private var baselinePixels:NativePixels?
    private var edited:NativePixels?
    private var rawKey=Data(),baseKey=Data(),editKey=Data()
    private var width=0,height=0,edge=0,developMS=0
    private var sampleCrop=CropSettings.identity
    private struct ComparisonKey:Equatable {
        let sample:SampleKey
        let width:Int
        let height:Int
    }
    private var comparisonCache:(key:ComparisonKey,bitmap:PreviewBitmap)?
    // Only developed preview samples are retained, never full-size export RAWs.
    // The worker owns this small LRU exclusively on its serial queue.
    private struct SampleKey:Equatable {
        let source:URL
        let size:Int64
        let modified:Date?
        let inode:UInt64?
        let options:Data
        let edge:Int
        let crop:CropSettings
    }
    private struct Sample {
        let key:SampleKey
        let pixels:NativePixels
        let hdr:NativePixels?
        let uncalibratedHDR:Bool
        let width:Int
        let height:Int
        let developmentMS:Int
        var cost:Int {pixels.width*pixels.height*12+(hdr.map{$0.width*$0.height*12} ?? 0)}
    }
    private var samples:[Sample]=[]
    private var activeSampleKey:SampleKey?
    // A codec change can reuse both the fitted native pixels and the
    // pre-encode display. Keep only the current geometry and adjustment.
    private struct PreviewRasters {
        let width:Int
        let height:Int
        let raw:NativePixels
        let styled:NativePixels
        var hdr:NativePixels?
    }
    private struct DisplayKey:Equatable {
        let width:Int
        let height:Int
        let hdrMapping:[Double]?
    }
    private var previewRasters:PreviewRasters?
    private var displayCache:(key:DisplayKey,frame:LiveDisplayFrame)?
    private func invalidatePreviewPixels() {previewRasters=nil;displayCache=nil}
    private let sampleBudget=96*1024*1024
    private func sampleKey(_ url:URL,options:[String:Any],edge:Int,crop:CropSettings)throws->SampleKey {
        let fm=FileManager.default
        var attrs=try fm.attributesOfItem(atPath:url.path)
        if attrs[.type] as? FileAttributeType == .typeSymbolicLink {
            attrs=try fm.attributesOfItem(atPath:url.resolvingSymlinksInPath().path)
        }
        return SampleKey(source:url,size:(attrs[.size] as? NSNumber)?.int64Value ?? 0,
                         modified:attrs[.modificationDate] as? Date,inode:(attrs[.systemFileNumber] as? NSNumber)?.uint64Value,
                         options:try jsonData(PhotoSource.isRendered(url) ? [:]:options),
                         edge:edge,crop:crop.sanitized)
    }
    private func activate(_ sample:Sample) {
        let key=sample.key
        source=key.source;raw=sample.pixels;sourceHDR=sample.hdr;sourceHasUncalibratedHDR=sample.uncalibratedHDR
        width=sample.width;height=sample.height;edge=key.edge;sampleCrop=key.crop
        rawKey=key.options;baseKey=Data();editKey=Data();baselinePixels=nil;edited=nil
        developMS=sample.developmentMS;activeSampleKey=key
        invalidatePreviewPixels()
    }
    private func takeCachedSample(_ key:SampleKey)->Sample? {
        guard let index=samples.firstIndex(where:{$0.key==key}) else{return nil}
        let sample=samples.remove(at:index);samples.append(sample)
        return sample
    }
    private func remember(_ sample:Sample) {
        samples.removeAll{$0.key==sample.key}
        guard sample.key.edge>0,sample.cost<=sampleBudget else{return}
        samples.append(sample)
        while samples.count>4 || samples.reduce(0,{$0+$1.cost})>sampleBudget {samples.removeFirst()}
    }
    init(quality:QualityOfService = .userInitiated,cpuBudget:Int?=nil)throws {
        baseline=try NativePipeline.loadBaseline()
        let cores=ProcessInfo.processInfo.activeProcessorCount
        self.cpuBudget=cpuBudget ?? ((quality == .utility || quality == .background) ? max(1,cores/2):cores)
    }
    private func size(_ url:URL)throws->Int64 {try FileManager.default.attributesOfItem(atPath:url.path)[.size] as? Int64 ?? 0}
    @discardableResult private func load(_ url:URL,options:[String:Any],edge:Int,crop:CropSettings = .identity)throws->Bool {
        let key=try sampleKey(url,options:options,edge:edge,crop:crop)
        if activeSampleKey==key,raw != nil{return true}
        if let sample=takeCachedSample(key) {activate(sample);return true}
        let start=now,crop=key.crop,developmentEdge=crop.isIdentity ? edge:0
        let rendered=try PhotoSource.isRendered(url) ? NativePipeline.renderedSource(url):nil
        let (pixels,w,h)=try rendered.map{try NativePipeline.developRendered($0,edge:developmentEdge)}
            ?? NativePipeline.develop(url,options:options,edge:developmentEdge)
        let sample=crop.isIdentity ? pixels:try NativePipeline.cropSample(pixels,crop:crop,edge:edge)
        var hdr:NativePixels?,uncalibrated=false
        if rendered?.hasHDR==true {
            if let expanded=rendered?.expanded {
                let original=try AuxiliaryImage.decodedPixels(expanded,width:pixels.width,height:pixels.height,hdr:true)
                hdr=crop.isIdentity ? original:try NativePipeline.cropSample(original,crop:crop,edge:edge)
            }else{uncalibrated=true}
        }
        let entry=Sample(key:key,pixels:sample,hdr:hdr,uncalibratedHDR:uncalibrated,width:w,height:h,developmentMS:milliseconds(start))
        activate(entry);remember(entry)
        return false
    }
    /// Neutral comparisons can reuse identical development without changing
    /// the active photo or disturbing its styled/encoded preview state.
    private func neutralSample(_ key:SampleKey,options:[String:Any])throws->(pixels:NativePixels,reused:Bool) {
        if let cached=takeCachedSample(key) {return (cached.pixels,true)}
        let started=now
        let (pixels,w,h)=try NativePipeline.develop(key.source,options:options,edge:key.crop.isIdentity ? key.edge:0)
        let sample=key.crop.isIdentity ? pixels:try NativePipeline.cropSample(pixels,crop:key.crop,edge:key.edge)
        // Comparison only needs the SDR base. Keep incomplete HDR samples out of the cache.
        if !PhotoSource.isRendered(key.source) {
            remember(Sample(key:key,pixels:sample,hdr:nil,uncalibratedHDR:false,width:w,height:h,developmentMS:milliseconds(started)))
        }
        return (sample,false)
    }
    private func original(options:[String:Any])throws->(bitmap:PreviewBitmap,reused:Bool) {
        guard let source=source,let raw=raw else{throw nativeFailure("Open a RAW photo first")}
        let key=try sampleKey(source,options:options,edge:1440,crop:.identity)
        let (pixels,reused)=try sampleCrop.isIdentity && rawKey==key.options ? (raw,true):neutralSample(key,options:options)
        let (w,h)=NativePipeline.fit(pixels.width,pixels.height,boxWidth:1440,boxHeight:1440)
        return (PreviewBitmap(image:try NativePipeline.bitmap(pixels.resized(w,h),gammaEncode:true)),reused)
    }
    /// The neutral comparison must use the same crop geometry and pixel
    /// dimensions, but never inherit RAW development or styling edits.
    private func comparison(options:[String:Any],crop:CropSettings,width:Int,height:Int)throws->PreviewBitmap {
        guard let source=source,let raw=raw else{throw nativeFailure("Open a photo first")}
        let version=try sampleKey(source,options:options,edge:edge,crop:crop)
        let key=ComparisonKey(sample:version,width:width,height:height)
        if let cached=comparisonCache,cached.key==key {return cached.bitmap}
        let sample=try rawKey==version.options && sampleCrop==crop ? raw:neutralSample(version,options:options).pixels
        let bitmap=PreviewBitmap(image:try NativePipeline.bitmap(sample.resized(width,height),gammaEncode:true))
        comparisonCache=(key,bitmap)
        return bitmap
    }
    private func addOriginal(options:[String:Any],to result:inout [String:Any])throws {
        let original=try original(options:options)
        result["original_image"]=original.bitmap;result["original_development_cached"]=original.reused
    }
    private func ensure(_ url:URL,preset:[String:Any],edge:Int,crop:CropSettings = .identity)throws->Bool {
        try load(url,options:dictionary(preset,"raw_options"),edge:edge,crop:crop)
    }
    private func style(raw:NativePixels,preset:[String:Any],cache:Bool)throws->NativePixels {
        let baseNames=["tone_in","tone_out","tone_bezier","color_coefficients","tone_strength","color_strength","residual_limit","chroma_refinement"]
        let editNames=["live_light","slider_approximation","hue_adjustments","detail_options"]
        if !cache{return try raw.styled(preset,stage:0).styled(preset,stage:1)}
        let nextBase=try jsonData(preset.filter{baseNames.contains($0.key)})
        if baselinePixels==nil || nextBase != baseKey {
            baselinePixels=try raw.styled(preset,stage:0);baseKey=nextBase;edited=nil
        }
        let nextEdit=try jsonData(preset.filter{editNames.contains($0.key)})
        if edited==nil || nextEdit != editKey {
            edited=try baselinePixels!.styled(preset,stage:1);editKey=nextEdit
            invalidatePreviewPixels()
        }
        return edited!
    }
    private func preview(_ url:URL,preset:[String:Any],edge:Int,originalOptions:[String:Any]?,comparisonOptions:[String:Any]?,live:Bool=false)throws->[String:Any] {
        let crop=CropSettings(dictionary:dictionary(preset,"crop"))
        let start=now,cached=try ensure(url,preset:preset,edge:edge,crop:crop)
        guard let raw=raw else{throw nativeFailure("RAW missing")}
        let styled=try style(raw:raw,preset:preset,cache:true)
        let output=dictionary(preset,"export_options")
        let (fullW,fullH)=crop.nativeDimensions(width:width,height:height)
        let (tw,th)=NativePipeline.target(fullW,fullH,options:output)
        let (pw,ph)=NativePipeline.fit(tw,th,boxWidth:edge,boxHeight:edge)
        let (w,h)=NativePipeline.fit(styled.width,styled.height,boxWidth:pw,boxHeight:ph)
        let format=AdvancedSettings.outputName(preset["output_selection"] as? String ?? "jpeg_hdr")
        let wantsHDR=format != "jpeg_sdr" && format != "avif_sdr"
        let invalidHDR=sourceHasUncalibratedHDR && wantsHDR
        let renderHDR=wantsHDR && !invalidHDR
        var rasters:PreviewRasters
        if let cached=previewRasters,cached.width==w,cached.height==h {rasters=cached}
        else {rasters=try PreviewRasters(width:w,height:h,raw:raw.resized(w,h),styled:styled.resized(w,h))}
        if renderHDR,rasters.hdr==nil {rasters.hdr=try sourceHDR?.resized(w,h)}
        previewRasters=rasters
        let a=rasters.raw,b=rasters.styled,hdr=renderHDR ? rasters.hdr:nil
        let before=try activeSampleKey?.size ?? size(url)
        let encode:()->[String:Any] = {
            // Immutable developed/styled buffers, independent of the foreground worker.
            do {
                if invalidHDR {throw nativeFailure("Embedded HDR map lacks usable calibration; choose SDR or preserve the original container.")}
                let encodeStart=now
                let (image,selected)=try NativePipeline.encode(raw:a,styled:b,preset:preset,format:format,sourceHDR:hdr)
                return ["image":image,"encode_ms":milliseconds(encodeStart),"sizes":selected==format ? [format:Int64((Double(image.count)*Double(tw*th)/Double(w*h)).rounded())]:[:],"preview_format":selected,"proxy_bytes":image.count,"original_bytes":before]
            } catch {return ["encoding_error":error.localizedDescription]}
        }
        var result:[String:Any]=["development_ms":developMS,"development_cached":cached,"original_bytes":before,"width":width,"height":height,"target_width":tw,"target_height":th]
        if live {
            let mapping=dictionary(preset,"hdr_options")
            let key=DisplayKey(width:w,height:h,hdrMapping:renderHDR ? [
                number(preset,"hdr_strength",1),number(mapping,"headroom",4),number(mapping,"scene_scale",4),
                number(mapping,"threshold",0.65),number(mapping,"transition",0.35)
            ]:nil)
            if let cached=displayCache,cached.key==key {result["display"]=cached.frame}
            else {
                let matchingGeometry=displayCache.flatMap{$0.key.width==w && $0.key.height==h ? $0.frame.sdr:nil}
                let sdr=try matchingGeometry ?? NativePipeline.bitmap(b)
                var display=sdr
                if renderHDR {
                    let json=try jsonString(preset)
                    let rgba=try NativePipeline.data(json.withCString{pl_preview_hdr(a.pointer,b.pointer,hdr?.pointer,$0)})
                    guard let provider=CGDataProvider(data:rgba as CFData),
                          let image=CGImage(width:w,height:h,bitsPerComponent:16,bitsPerPixel:64,bytesPerRow:w*8,space:NativePipeline.linear,
                            bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue).union([.floatComponents,.byteOrder16Little]),
                            provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent) else{throw nativeFailure("Cannot create HDR display bitmap")}
                    display=image
                }
                let frame=LiveDisplayFrame(image:display,sdr:sdr)
                displayCache=(key,frame);result["display"]=frame
            }
            result["preview_format"]=format;result["encode_preview"]=encode
        } else {
            let encoded=encode()
            if let error=encoded["encoding_error"] as? String {throw nativeFailure(error)}
            result.merge(encoded){_,new in new}
        }
        if let options=originalOptions {try addOriginal(options:options,to:&result)}
        if !crop.isIdentity,let options=comparisonOptions ?? originalOptions {
            result["comparison_image"]=try comparison(options:options,crop:crop,width:w,height:h)
        }
        result["ms"]=milliseconds(start)
        return result
    }

    func request(_ q:[String:Any])throws->[String:Any] {
        pl_set_cpu_budget(Int32(cpuBudget));defer{pl_set_cpu_budget(0)}
        let op=q["op"] as? String ?? "",advanced=dictionary(q,"advanced")
        let url=(q["path"] as? String).map{URL(fileURLWithPath:$0).standardizedFileURL} ?? source
        let preset=NativePipeline.preset(settings:dictionary(q,"settings"),advanced:advanced,baseline:baseline,renderedSource:url.map{PhotoSource.isRendered($0)} ?? false)
        switch op {
        case "load":
            guard let url=url else{throw nativeFailure("Open a RAW photo first")}
            try load(url,options:dictionary(advanced,"raw_options"),edge:1440)
            var r:[String:Any]=["width":width,"height":height,"original_bytes":try size(url),"development_ms":developMS]
            if let options=q["original_options"] as? [String:Any]{try addOriginal(options:options,to:&r)}
            return r
        case "auto_exposure":
            guard let url=url,!PhotoSource.isRendered(url) else{throw nativeFailure("Select a RAW photo")}
            // RAW exposure is an absolute development setting, not an
            // additive correction to a previously exposed RAW.
            let options=NativePipeline.meterRawOptions(dictionary(advanced,"raw_options"),rawStage:q["raw_stage"] as? Bool ?? false)
            let pixels:NativePixels
            if source==url,sampleCrop.isIdentity,rawKey == (try jsonData(options)),let cached=raw {pixels=cached}
            else {pixels=try NativePipeline.develop(url,options:options,edge:768).0}
            let meter=try NativePipeline.autoExposure(pixels,target:number(q,"target",0.0325),highlightCeiling:number(q,"highlight_ceiling",1.2))
            return ["ev":meter.ev,"median":meter.median,"peak":meter.peak]
        case "thumbnail":
            guard let url=url else{throw nativeFailure("Open a RAW photo first")}
            return ["image":try NativePipeline.thumbnail(url,options:dictionary(q,"raw_options"))]
        case "thumbnail_bitmap":
            guard let url=url else{throw nativeFailure("Open a photo first")}
            return ["raster":CarouselRaster(image:try NativePipeline.thumbnailBitmap(url,options:dictionary(q,"raw_options")),original:nil)]
        case "filmstrip_thumbnail":
            guard let url=url else{throw nativeFailure("Open a photo first")}
            // A display-only miniature needs neither output encoding, an
            // HDR reconstruction, nor a 1440px original/comparison proxy.
            let crop=CropSettings(dictionary:dictionary(preset,"crop"))
            let options=PhotoSource.isRendered(url) ? [:]:dictionary(preset,"raw_options")
            let developed:NativePixels,w:Int,h:Int,reduced:Bool
            if crop.isIdentity && q["exact_thumbnail"] as? Bool != true {
                (developed,w,h,reduced)=try NativePipeline.developMiniature(url,options:options)
            } else {
                (developed,w,h)=try NativePipeline.develop(url,options:options,edge:crop.isIdentity ? 384:0)
                reduced=false
            }
            let sample=try NativePipeline.cropSample(developed,crop:crop,edge:384)
            let styled=try style(raw:sample,preset:preset,cache:false)
            let (cw,ch)=crop.nativeDimensions(width:w,height:h)
            let (tw,th)=NativePipeline.target(cw,ch,options:dictionary(preset,"export_options"))
            let (pw,ph)=NativePipeline.fit(styled.width,styled.height,boxWidth:min(384,tw),boxHeight:min(384,th))
            let image=try NativePipeline.bitmap(styled.resized(pw,ph))
            let original=q["include_original"] as? Bool==true ? try? NativePipeline.thumbnailBitmap(url,options:dictionary(q,"original_options")):nil
            return ["raster":CarouselRaster(image:image,original:original),"reduced_development":reduced]
        case "crop_preview":
            guard let url=url else{throw nativeFailure("Open a RAW photo first")}
            _=try ensure(url,preset:preset,edge:1440)
            guard let raw=raw else{throw nativeFailure("RAW missing")}
            let styled=try style(raw:raw,preset:preset,cache:true)
            return ["image":PreviewBitmap(image:try NativePipeline.bitmap(styled))]
        case "preview","filmstrip_preview","live_preview":
            guard let url=url else{throw nativeFailure("Open a RAW photo first")}
            return try preview(url,preset:preset,edge:integer(q,"long_edge",1440),originalOptions:q["original_options"] as? [String:Any],comparisonOptions:q["comparison_options"] as? [String:Any],live:op=="live_preview")
        case "save_profile":
            var p=preset;p["name"]=q["name"];p["photo_lab_profile_version"]=1;p.removeValue(forKey:"reference_holdout_psnr_db")
            let path=URL(fileURLWithPath:q["destination"] as! String)
            try JSONSerialization.data(withJSONObject:p,options:[.prettyPrinted,.sortedKeys]).write(to:path,options:.withoutOverwriting)
            return ["preset":path.path]
        case "export","measure_export":
            guard let url=url else{throw nativeFailure("Open a RAW photo first")}
            return try export(url,preset:preset,folder:URL(fileURLWithPath:q["destination"] as? String ?? NSTemporaryDirectory()),editor:q["editor_settings"] ?? NSNull(),overwrite:q["overwrite"] as? [String:String],virtualCopy:q["virtual_copy"] as? VirtualPhotoCopy,measureOnly:op=="measure_export")
        default:throw nativeFailure("Unknown native image operation: "+op)
        }
    }

    /// For an uncalibrated Apple gain map, preserve all embedded data exactly.
    func preserveOriginal(_ source:URL,preset:[String:Any],folder:URL)throws->[String:Any] {
        let started=now,original=try Data(contentsOf:source),before=try size(source)
        guard original.count==before,
          let src=CGImageSourceCreateWithData(original as CFData,nil),
          let props=CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [String:Any],
          let w=props[kCGImagePropertyPixelWidth as String] as? Int,
          let h=props[kCGImagePropertyPixelHeight as String] as? Int else{throw nativeFailure("Cannot validate original JPEG container")}
        let dates=OriginalDates.fields(for:source,exif:dictionary(props,kCGImagePropertyExifDictionary as String),
            entries:[:],packets:[CGImageSourceCopyMetadataAtIndex(src,0,nil)].compactMap{$0})
        let digest=try EmbeddedRecipe.fingerprint(source)
        let result=try ExportPairWriter.publish(source:source,folder:folder,stem:source.deletingPathExtension().lastPathComponent,ext:".jpg",image:original,overwrite:nil){file in
            let receipt:[String:Any]=["selected_file":file,"selected_format":"jpeg_original_container","selected_bytes":original.count,"width":w,"height":h,"original_hdr_gain_map":true,"hdr_source":"uncalibrated_original_preserved","raw_bytes":before]
            var document=RecipeVersions.stamp(["source_file":source.lastPathComponent,"source_path":source.path,"output_file":file,"editor_settings":NSNull(),"pipeline_preset":preset,"export_result":receipt,"source_sha256":digest,"source_bytes":before],studio:StudioBuild.version)
            for (key,value) in dates {document[key]=value}
            return try JSONSerialization.data(withJSONObject:document,options:[.prettyPrinted,.sortedKeys])
        }
        return ["file":result.0.path,"sidecar":result.1.path,"folder":folder.path,"sizes":["jpeg_original_container":before],"export_ms":milliseconds(started),"development_ms":0,"original_bytes":before,"target_width":w,"target_height":h,"original_hdr_gain_map":true,"hdr_source":"uncalibrated_original_preserved"]
    }
    func export(_ url:URL,preset:[String:Any],folder:URL,editor:Any,overwrite:[String:String]?=nil,virtualCopy:VirtualPhotoCopy?=nil,measureOnly:Bool=false)throws->[String:Any] {
        pl_set_cpu_budget(Int32(cpuBudget));defer{pl_set_cpu_budget(0)}
        let started=now,source=url.resolvingSymlinksInPath()
        let before=try size(source),format=AdvancedSettings.outputName(preset["output_selection"] as? String ?? "jpeg_hdr")
        var effective=preset
        guard ["jpeg_sdr","jpeg_hdr","avif_sdr","avif_pq"].contains(format) else{throw nativeFailure("Choose JPEG or AVIF for export")}
        effective["output_selection"]=format
        var encoding=dictionary(preset,"export_options")
        for key in ["quality","bit_depth","chroma","lossless"] where encoding["avif_"+key]==nil {
            encoding["avif_"+key]=encoding["heic_"+key]
        }
        effective["export_options"]=encoding.filter{!$0.key.hasPrefix("heic_")}
        var metering:[String:Any]?=nil
        let options=dictionary(preset,"raw_options")
        let auto=dictionary(preset,"auto_exposure")
        let rendered=try PhotoSource.isRendered(source) ? NativePipeline.renderedSource(source):nil
        let (full,fw,fh)=try rendered.map{try NativePipeline.developRendered($0,edge:0)}
            ?? NativePipeline.develop(source,options:options,edge:0)
        if !auto.isEmpty && !PhotoSource.isRendered(source) {
            let target=number(auto,"target",0.0325),ceiling=number(auto,"highlightCeiling",1.2)
            guard target.isFinite,ceiling.isFinite,(0.005...0.25).contains(target),(0.8...1.5).contains(ceiling),
                  auto["raw"] as? Bool==false,auto["creative"] as? Bool==true else{throw nativeFailure("Invalid creative auto exposure recipe")}
            let meterStart=now
            // LibRaw Auto brightness has already run; reuse developed pixels
            // and sample at a fixed size. No second RAW development.
            let (mw,mh)=NativePipeline.fit(full.width,full.height,boxWidth:768,boxHeight:768)
            let meter=try NativePipeline.autoExposure(full.resized(mw,mh),target:target,highlightCeiling:ceiling)
            var light=dictionary(preset,"live_light");light["exposure"]=meter.ev
            effective["live_light"]=light
            metering=["raw_ev":number(options,"raw_ev",0),"raw_auto_brightness":options["auto_bright"] as? Bool ?? AdvancedSettings.defaultAutoBright,
                      "creative_ev":meter.ev,"creative_median":meter.median,"creative_peak":meter.peak,
                      "meter_ms":milliseconds(meterStart),"raw_developments":1,"target":target,"highlightCeiling":ceiling]
        }
        let crop=CropSettings(dictionary:dictionary(effective,"crop"))
        let (cw,ch)=crop.nativeDimensions(width:fw,height:fh)
        let (w,h)=NativePipeline.target(cw,ch,options:dictionary(preset,"export_options"))
        let a=try full.cropped(crop,width:w,height:h),b=try style(raw:a,preset:effective,cache:false)
        let hasSourceHDR=rendered?.hasHDR ?? false
        let hdr:NativePixels?
        if hasSourceHDR && format != "jpeg_sdr" && format != "avif_sdr" {
            let expanded=rendered?.expanded
            let original=try AuxiliaryImage.decodedPixels(expanded,width:full.width,height:full.height,hdr:true)
            hdr=try original.cropped(crop,width:w,height:h)
        }else{hdr=nil}
        let development=milliseconds(started)
        let rawInfo=pl_capture_properties(full.pointer) as? [String:Any] ?? [:]
        var metadata=NativePipeline.captureProperties(source,opened:rendered,raw:rawInfo)
        var capture:[String:Any]=["width":w,"height":h,"selected_format":format]
        if let metering {capture["auto_exposure"]=metering.filter{$0.key != "meter_ms"}}
        var recipe=RecipeVersions.stamp(["source_file":source.lastPathComponent,
            "source_bytes":before,"editor_settings":editor,"pipeline_preset":effective,"export_result":capture],studio:StudioBuild.version)
        if let virtualCopy {recipe["virtual_copy"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(virtualCopy))}
        if (editor as? [String:Any])?.isEmpty==true {recipe["editor_settings"]=NSNull()}
        for (key,value) in metadata["SourceDates"] as? [String:String] ?? [:] {recipe[key]=value}
        let packet=try EmbeddedRecipe.packet(metadata["XMP"] as? Data,document:recipe,source:source,
            jpeg:format.hasPrefix("jpeg"),measureOnly:measureOnly)
        metadata["XMP"]=packet.data
        let (image,selected)=try NativePipeline.encode(raw:a,styled:b,preset:effective,format:format,metadata:metadata,sourceHDR:hdr,recipe:recipe)
        guard selected==format,try size(source)==before,
              let decoded=CGImageSourceCreateWithData(image as CFData,nil),
              let props=CGImageSourceCopyPropertiesAtIndex(decoded,0,nil) as? [String:Any],
              (props[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue==w,
              (props[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue==h else{throw nativeFailure("Output validation failed")}
        if measureOnly {
            return ["sizes":[format:Int64(image.count)],"original_bytes":before]
        }
        let ext=format.hasPrefix("avif") ? ".avif":".jpg"
        let stem=virtualCopy?.stem(for:source) ?? source.deletingPathExtension().lastPathComponent
        let result=try ExportPairWriter.publish(source:source,folder:folder,stem:stem,ext:ext,image:image,overwrite:overwrite) {file in
            var receipt:[String:Any]=["source":source.lastPathComponent,"width":w,"height":h,"raw_bytes":before,"development_seconds":Double(development)/1000,"selected_format":format,"selected_file":file,"selected_bytes":image.count,"export_ms":milliseconds(started),"original_hdr_gain_map":rendered?.hasGainMap ?? false,"hdr_source":hdr != nil ? "imageio_preserved":"none_or_raw"]
            if let metering=metering {receipt["auto_exposure"]=metering}
            var document=recipe
            document["source_sha256"]=packet.digest
            document["source_path"]=source.path;document["output_file"]=file
            document["editor_settings"]=editor;document["export_result"]=receipt
            return try JSONSerialization.data(withJSONObject:document,options:[.prettyPrinted,.sortedKeys])
        }
        var report:[String:Any]=["file":result.0.path,"sidecar":result.1.path,"folder":folder.path,"sizes":[format:Int64(image.count)],"export_ms":milliseconds(started),"development_ms":development,"original_bytes":before,"target_width":w,"target_height":h,"original_hdr_gain_map":rendered?.hasGainMap ?? false,"hdr_source":hdr != nil ? "imageio_preserved":"none_or_raw"]
        if let metering=metering {report["auto_exposure"]=metering}
        return report
    }
}

enum ExportPairWriter {
    private static let publicationLock=NSLock()
    static func publish(source:URL,folder:URL,stem:String,ext:String,image:Data,overwrite:[String:String]?,sidecar:(String)throws->Data)throws->(URL,URL) {
        publicationLock.lock();defer{publicationLock.unlock()}
        let fm=FileManager.default,folder=folder.resolvingSymlinksInPath()
        guard (try folder.resourceValues(forKeys:[.isDirectoryKey])).isDirectory==true else{throw nativeFailure("Choose an existing destination folder")}
        let settingsFolder=folder.appendingPathComponent(".sss",isDirectory:true)
        func pair(_ name:String)->(URL,URL){(folder.appendingPathComponent(name+ext),settingsFolder.appendingPathComponent(name+ext+".sss.json"))}
        func exists(_ url:URL)->Bool {fm.fileExists(atPath:url.path) || (try? fm.destinationOfSymbolicLink(atPath:url.path)) != nil}
        if !exists(settingsFolder) {
            try fm.createDirectory(at:settingsFolder,withIntermediateDirectories:false)
        }
        let directory=try settingsFolder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard directory.isDirectory==true,directory.isSymbolicLink != true else{throw nativeFailure("The .sss path must be a regular directory")}
        if let overwrite=overwrite {
            guard let name=overwrite["file"],let settings=overwrite["sidecar"],name==URL(fileURLWithPath:name).lastPathComponent,name.hasSuffix(ext) else{throw nativeFailure("Invalid overwrite target")}
            let base=String(name.dropLast(ext.count))
            guard base==stem || base.hasPrefix(stem+"-"),settings==name+".sss.json" else{throw nativeFailure("Invalid overwrite pair")}
            let urls=pair(base)
            let targets=[urls.0,urls.1]
            guard targets.allSatisfy({$0.resolvingSymlinksInPath() != source}) else{throw nativeFailure("Cannot overwrite original RAW")}
            var backups:[Data?]=[]
            for target in targets {
                if exists(target) {
                    let r=try target.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
                    guard r.isRegularFile==true,r.isSymbolicLink != true else{throw nativeFailure("Cannot overwrite non-regular file")}
                    backups.append(try Data(contentsOf:target))
                }else{backups.append(nil)}
            }
            let settingsData=try sidecar(urls.0.lastPathComponent)
            var written=0
            do {
                try image.write(to:urls.0,options:.atomic);written=1
                try settingsData.write(to:urls.1,options:.atomic);written=2
            } catch {
                for i in 0..<written {if let previous=backups[i]{try previous.write(to:targets[i],options:.atomic)}else{try fm.removeItem(at:targets[i])}}
                throw error
            }
            return urls
        }
        let formatter=DateFormatter();formatter.locale=Locale(identifier:"en_US_POSIX");formatter.dateFormat="yyyyMMdd-HHmmss"
        let timestamp=formatter.string(from:Date())
        var index=0
        while true {
            let name=index==0 ? stem : stem+"-"+timestamp+(index==1 ? "":"-"+String(index))
            let urls=pair(name);index+=1
            if exists(urls.0)||exists(urls.1){continue}
            let settings=try sidecar(urls.0.lastPathComponent)
            do {try image.write(to:urls.0,options:.withoutOverwriting)}
            catch {if exists(urls.0){continue};throw error}
            do {try settings.write(to:urls.1,options:.withoutOverwriting);return urls}
            catch {try fm.removeItem(at:urls.0);if exists(urls.1){continue};throw error}
        }
    }
}
