import Foundation
import CryptoKit
import ImageIO
import zlib

/// A portable sidecar. Absolute paths and the final file's size/timing stay local.
struct EmbeddedRecipe {
    private static let namespace="https://carlosguerrero.com/ns/sss/1.0/"
    private static let limit=2*1024*1024
    private static var tooLarge:NSError {
        NSError(domain:"PhotoLab",code:12,userInfo:[NSLocalizedDescriptionKey:"Cannot fit the editing settings in the image metadata."])
    }
    let data:Data
    let sourceBytes:Int64
    let digest:String

    // Preview exposes EXIF User Comment but collapses line breaks. Use short,
    // separated groups and the effective preset (including bypass and metering).
    static func userComment(_ original:String,document:[String:Any],sourceHDR:Bool)->String {
        guard let preset=document["pipeline_preset"] as? [String:Any],
              let result=document["export_result"] as? [String:Any],
              let format=result["selected_format"] as? String,
              let w=result["width"] as? Int,let h=result["height"] as? Int,
              let source=document["source_file"] as? String else{return original}
        func values(_ key:String)->[String:Any] {preset[key] as? [String:Any] ?? [:]}
        func n(_ fields:[String:Any],_ key:String,_ fallback:Double=0)->Double {
            (fields[key] as? NSNumber)?.doubleValue ?? fallback
        }
        func display(_ value:Double)->String {
            var s=String(format:"%.2f",locale:Locale(identifier:"en_US_POSIX"),value)
            if s.contains(".") {
                while s.last=="0" {s.removeLast()}
                if s.last=="." {s.removeLast()}
            }
            return s=="-0" ? "0":s
        }
        func percent(_ value:Double)->String {display(value*100)+"%"}
        let light=values("live_light"),color=values("slider_approximation"),detail=values("detail_options")
        let output=values("export_options"),hdr=values("hdr_options")
        let formats=["jpeg_hdr":"Ultra HDR JPEG","jpeg_sdr":"JPEG SDR","avif_pq":"AVIF HDR PQ","avif_sdr":"AVIF SDR"]
        let quality:String
        if format.hasPrefix("jpeg") {
            quality="Q"+display(n(output,"jpeg_quality",40))
        } else if format=="avif_sdr" && n(output,"avif_lossless") != 0 {
            quality="lossless"
        } else {
            let q=Int(max(0,min(100,n(output,"avif_quality",40))))
            quality="QP"+String(((100-q)*63+50)/100)
        }
        let filename=(source as NSString).lastPathComponent.components(separatedBy:.controlCharacters).joined(separator:" ")
        let name=filename.utf16.count>44 ? String(filename.unicodeScalars.prefix(20))+"...":filename
        let prefix="SSS [Source "
        // Preview truncates the displayed comment at 256 characters. Keep the
        // summary first, adding optional groups only if the whole group fits.
        var summary=prefix+name+" | \(formats[format] ?? format) \(w)x\(h) \(quality)"
        summary+=" | Exposure \(display(n(light,"exposure"))) EV"
        func add(_ group:String) {
            let next=summary+" | "+group
            if next.utf16.count<255 {summary=next}
        }
        if format=="jpeg_hdr" || format=="avif_pq" {
            let gain=sourceHDR ? "original gain":"headroom \(display(n(hdr,"headroom",4)))x"
            add("HDR boost \(percent(n(preset,"hdr_strength",1))), "+gain)
        }
        add("Highlights \(display(n(light,"highlights"))) EV, shadows \(display(n(light,"shadows"))) EV")
        add("Saturation \(percent(n(color,"saturation_response")*0.16)), vibrance \(percent(n(color,"vibrance_response")*0.26))")
        add("Warmth \(percent(n(light,"warmth"))), tint \(percent(n(light,"tint")))")
        add("Contrast "+percent(n(light,"contrast")))
        let crop=CropSettings(dictionary:values("crop"))
        if !crop.isIdentity {
            add("Crop \(percent(crop.width)) x \(percent(crop.height)), rotation \(display(crop.totalAngle)) deg")
        }
        if n(detail,"sharpen") != 0 || n(detail,"smooth") != 0 {
            add("Sharpen \(percent(n(detail,"sharpen"))), smoothing \(percent(n(detail,"smooth")))")
        }
        if let date=document["source_archive_date"] as? String {add(date)}
        summary+="]"

        // Keep a camera note verbatim after the summary. Strip only a complete
        // Studio block on re-export, even when the filename contains brackets.
        var note=original
        if note.hasPrefix(prefix),let exposure=note.range(of:" | Exposure "),
           let end=note[exposure.upperBound...].firstIndex(of:"]") {
            let rest=note[note.index(after:end)...]
            if rest.isEmpty {note=""}
            else if rest.hasPrefix("\n\n") {note=String(rest.dropFirst(2))}
        }
        return note.isEmpty ? summary:summary+"\n\n"+note
    }

    static func fingerprint(_ url:URL)throws->String {
        let file=try FileHandle(forReadingFrom:url)
        defer {try? file.close()}
        var hash=SHA256()
        while let chunk=try file.read(upToCount:1024*1024),!chunk.isEmpty {hash.update(data:chunk)}
        return hash.finalize().map{String(format:"%02x",$0)}.joined()
    }

    private static func pack(_ document:[String:Any])throws->String {
        let json=try JSONSerialization.data(withJSONObject:document,options:[.sortedKeys])
        guard json.count<=limit else{throw tooLarge}
        var size=compressBound(uLong(json.count))
        var buffer=Data(count:Int(size))
        let result=buffer.withUnsafeMutableBytes {dst in json.withUnsafeBytes {src in
            compress2(dst.bindMemory(to:Bytef.self).baseAddress,&size,
                      src.bindMemory(to:Bytef.self).baseAddress,uLong(json.count),Z_DEFAULT_COMPRESSION)
        }}
        guard result==Z_OK else{throw CocoaError(.coderInvalidValue)}
        return "v1:\(json.count):"+buffer.prefix(Int(size)).base64EncodedString()
    }

    static func packet(_ descriptive:Data?,document:[String:Any],source:URL,jpeg:Bool,measureOnly:Bool)throws->(data:Data,digest:String) {
        // The fixed-length placeholder keeps exact size measurements free of extra source reads.
        let hash=try measureOnly ? String(repeating:"0",count:64):fingerprint(source)
        let recipe=try pack(document)
        func make(_ existing:Data?)->Data? {
            let metadata=existing.flatMap{CGImageMetadataCreateFromXMPData($0 as CFData)}
                .flatMap{CGImageMetadataCreateMutableCopy($0)} ?? CGImageMetadataCreateMutable()
            guard CGImageMetadataRegisterNamespaceForPrefix(metadata,namespace as CFString,"sss" as CFString,nil),
                  CGImageMetadataSetValueWithPath(metadata,nil,"sss:SourceFile" as CFString,source.lastPathComponent as CFString),
                  CGImageMetadataSetValueWithPath(metadata,nil,"sss:SourceSHA256" as CFString,hash as CFString),
                  CGImageMetadataSetValueWithPath(metadata,nil,"sss:Recipe" as CFString,recipe as CFString)
            else{return nil}
            for (key,name) in OriginalDates.xmpNames {
                if let date=document[key] as? String,
                   !CGImageMetadataSetValueWithPath(metadata,nil,("sss:"+name) as CFString,date as CFString) {return nil}
            }
            return CGImageMetadataCreateXMPData(metadata,nil) as Data?
        }
        // Reserve room in JPEG APP1 for the Ultra HDR container description.
        if let packet=make(descriptive),!jpeg || packet.count<=60*1024 {return (packet,hash)}
        if let packet=make(nil),packet.count<=60*1024 {return (packet,hash)}
        throw tooLarge
    }

    static func read(_ url:URL)->EmbeddedRecipe? {
        guard let source=CGImageSourceCreateWithURL(url as CFURL,nil),
              let metadata=CGImageSourceCopyMetadataAtIndex(source,0,nil) else{return nil}
        func field(_ name:String)->String? {
            guard let tag=CGImageMetadataCopyTagWithPath(metadata,nil,("sss:"+name) as CFString),
                  CGImageMetadataTagCopyNamespace(tag) as String? == namespace else{return nil}
            return CGImageMetadataTagCopyValue(tag) as? String
        }
        guard let value=field("Recipe"),value.utf8.count<=limit*2,
              let hash=field("SourceSHA256"),hash.utf8.count==64,hash.allSatisfy({$0.isHexDigit}) else{return nil}
        let parts=value.split(separator:":",maxSplits:2)
        guard parts.count==3,parts[0]=="v1",let length=Int(parts[1]),(1...limit).contains(length),
              let compressed=Data(base64Encoded:String(parts[2])),!compressed.isEmpty else{return nil}
        var size=uLong(length),json=Data(count:length)
        let result=json.withUnsafeMutableBytes {dst in compressed.withUnsafeBytes {src in
            uncompress(dst.bindMemory(to:Bytef.self).baseAddress,&size,
                       src.bindMemory(to:Bytef.self).baseAddress,uLong(compressed.count))
        }}
        guard result==Z_OK,size==length,
              let doc=(try? JSONSerialization.jsonObject(with:json)) as? [String:Any],
              doc["photo_lab_sidecar_version"] as? Int==1,doc["source_path"]==nil,doc["output_file"]==nil,
              let name=doc["source_file"] as? String,!name.isEmpty,name != ".",name != "..",
              !name.contains("/"),!name.contains("\0"),name==field("SourceFile"),
              let bytes=(doc["source_bytes"] as? NSNumber)?.int64Value,bytes>0,
              doc["pipeline_preset"] is [String:Any] else{return nil}
        return EmbeddedRecipe(data:json,sourceBytes:bytes,digest:hash.lowercased())
    }

    static func settingsData(_ url:URL)throws->Data {
        guard PhotoSource.isRendered(url) else{return try Data(contentsOf:url)}
        guard let recipe=read(url) else{
            throw NSError(domain:"PhotoLab",code:12,userInfo:[NSLocalizedDescriptionKey:"This image has no readable Studio editing settings."])
        }
        return recipe.data
    }
}
