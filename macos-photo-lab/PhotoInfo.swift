import Foundation
import ImageIO
import struct SwiftUI.Path

/// Read the file's metadata independently of preview development and unsaved edits.
struct PhotoInfo:Sendable {
    struct Field:Sendable {
        let name:String,value:String
        let matrix:CoefficientMatrix?
        let curve:ToneCurve?
        init(_ name:String,_ value:String) {self.name=name;self.value=value;matrix=nil;curve=nil}
        init(_ name:String,matrix:CoefficientMatrix) {
            self.name=name;self.matrix=matrix;curve=nil
            value=matrix.tabSeparated
        }
        init(_ name:String,curve:ToneCurve) {
            self.name=name;self.curve=curve;matrix=nil
            value=curve.tabSeparated
        }
        func matches(_ query:String)->Bool {
            name.localizedCaseInsensitiveContains(query) || value.localizedCaseInsensitiveContains(query) ||
            curve?.matches(query) == true ||
            matrix?.rows.contains(where:{$0.contains(where:{$0.display.contains(query)})}) == true
        }
    }
    struct Cell:Sendable {
        let exact:String,display:String
        init(_ n:NSNumber) {
            exact=n is NSDecimalNumber ? n.stringValue:String(n.doubleValue)
            let v=n.doubleValue
            display=v==0 ? "0":String(format:abs(v)<0.00001 || abs(v)>=100 ? "%.2e":"%.5f",v)
        }
    }
    struct ToneCurve:Sendable {
        let points:[CGPoint]
        let pairs:[(input:Cell,output:Cell)]
        let path:Path
        let tabSeparated:String

        let aliases:[String]
        init?(_ dict:[String:Any],input:String,output:String,bezier:String,aliases:[String]) {
            guard let xs=dict[input] as? [NSNumber],let ys=dict[output] as? [NSNumber],
                  xs.count>=2,xs.count==ys.count,
                  (xs+ys).allSatisfy({CFGetTypeID($0) != CFBooleanGetTypeID()}) else{return nil}
            let knots=LuminanceKnots(inputs:xs.map(\.doubleValue),outputs:ys.map(\.doubleValue))
            guard knots.valid else{return nil}
            self.aliases=aliases+[input,output]
            points=zip(knots.inputs,knots.outputs).map{CGPoint(x:$0,y:$1)}
            pairs=zip(xs,ys).map{(Cell($0),Cell($1))}
            tabSeparated=(["Tone in\tTone out"]+pairs.map{$0.input.exact+"\t"+$0.output.exact}).joined(separator:"\n")

            // Build the normalized path during the background metadata read.
            var line=Path()
            line.move(to:points[0])
            if let handles=dict[bezier] as? [[Double]],handles.count==points.count-1,
               handles.allSatisfy({$0.count==4 && $0.allSatisfy{(0...1).contains($0)}}) {
                let spline=BezierCurve(x:knots.inputs,y:knots.outputs,handles:handles)
                for i in handles.indices {
                    let c=spline.control(i)
                    line.addCurve(to:points[i+1],control1:c[1],control2:c[2])
                }
            } else {
                for p in points.dropFirst() {line.addLine(to:p)}
            }
            path=line
        }

        func nearest(to input:Double)->Int {
            var low=0,high=points.count-1
            while low<high {
                let mid=(low+high)/2
                if points[mid].x<input {low=mid+1} else {high=mid}
            }
            return low>0 && input-points[low-1].x<points[low].x-input ? low-1:low
        }

        func matchingPoint(_ query:String)->Int? {
            guard !query.isEmpty,query.contains(where:\.isNumber) else{return nil}
            return pairs.firstIndex {pair in
                pair.input.exact.contains(query) || pair.output.exact.contains(query) ||
                pair.input.display.contains(query) || pair.output.display.contains(query)
            }
        }

        func matches(_ query:String)->Bool {
            aliases.contains{$0.localizedCaseInsensitiveContains(query)} || matchingPoint(query) != nil
        }
    }
    struct CoefficientMatrix:Sendable {
        let rows:[[Cell]]
        let tabSeparated:String

        init?(_ value:Any) {
            guard let numbers=value as? [[NSNumber]],numbers.count==RGBCoefficients.terms.count,
                  numbers.allSatisfy({row in
                      row.count==RGBCoefficients.channels.count &&
                      row.allSatisfy{$0.doubleValue.isFinite && CFGetTypeID($0) != CFBooleanGetTypeID()}
                  }) else{return nil}
            rows=numbers.map{$0.map(Cell.init)}
            let header=["Term"]+RGBCoefficients.channels
            let lines=zip(RGBCoefficients.terms,rows).map{[$0]+$1.map(\.exact)}
            tabSeparated=([header]+lines).map{$0.joined(separator:"\t")}.joined(separator:"\n")
        }
    }
    struct Section:Sendable {
        let title:String,icon:String,fields:[Field],expanded:Bool
    }
    private(set) var sections:[Section]=[]
    private(set) var message:String?
    private(set) var subtitle=""

    private mutating func add(_ title:String,_ icon:String,_ fields:[Field],expanded:Bool=false) {
        if !fields.isEmpty {sections.append(Section(title:title,icon:icon,fields:fields,expanded:expanded))}
    }

    static func read(_ url:URL)->Self {
        var info=Self()
        guard let attrs=try? url.resourceValues(forKeys:[.fileSizeKey,.creationDateKey,.contentModificationDateKey]) else {
            info.message="This file is unavailable. Check that its drive is connected."
            return info
        }
        var file=[Field("Location",url.deletingLastPathComponent().path)]
        var line=[url.pathExtension.uppercased()]
        if let bytes=attrs.fileSize {
            line.append(ByteCountFormatter.string(fromByteCount:Int64(bytes),countStyle:.file))
            file.append(Field("File size",bytes.formatted()+" bytes"))
        }
        if let date=attrs.creationDate {file.append(Field("Created",date.formatted(date:.abbreviated,time:.standard)))}
        if let date=attrs.contentModificationDate {file.append(Field("Modified",date.formatted(date:.abbreviated,time:.standard)))}
        let options=[kCGImageSourceShouldCache:false] as CFDictionary
        let src=CGImageSourceCreateWithURL(url as CFURL,options)
        let properties=src.flatMap{CGImageSourceCopyPropertiesAtIndex($0,0,options) as? [String:Any]} ?? [:]
        let metadata=src.flatMap{CGImageSourceCopyMetadataAtIndex($0,0,nil)}
        if let w=properties["PixelWidth"] as? Int,let h=properties["PixelHeight"] as? Int {
            line.insert("\(w) × \(h)",at:1)
        }
        info.subtitle=line.joined(separator:"  ·  ")
        if properties.isEmpty && metadata==nil {info.message="No readable image metadata found."}
        let exif=properties["{Exif}"] as? [String:Any] ?? [:]
        info.add("Camera & capture","camera",capture(properties,exif),expanded:true)
        var recipeFields=[Field]()
        if let metadata,let recipe=EmbeddedRecipe.read(metadata),
           let doc=(try? JSONSerialization.jsonObject(with:recipe.data)) as? [String:Any] {
            let comment=exif["UserComment"] as? String ?? ""
            var edits=versionFields(doc)
            if let summary=EmbeddedRecipe.summary(doc,sourceHDR:comment.hasPrefix("SSS [") && comment.contains(", original gain")) {
                edits.insert(contentsOf:[Field("Original",summary.source),Field("Output",summary.output)],at:0)
                edits.append(Field("Exposure",summary.exposure))
                for group in summary.groups {edits.append(contentsOf:group.map(Field.init))}
            }
            info.add("Studio edits","slider.horizontal.3",edits,expanded:true)
            recipeFields=fields(doc,recipe:true)
        }
        info.add("File","doc",file)
        var image=[String:Any]()
        for key in properties.keys.sorted() {
            guard let dict=properties[key] as? [String:Any] else {image[key]=properties[key];continue}
            let title=key.trimmingCharacters(in:CharacterSet(charactersIn:"{}"))
            let names=["Exif":"EXIF","ExifAux":"EXIF · Lens & camera","GPS":"GPS · Location","IPTC":"IPTC · Description & rights"]
            info.add(names[title] ?? title,title=="GPS" ? "location":"tag",fields(dict))
        }
        info.add("Image","photo",fields(image))
        if let metadata {
            // Enumerate leaf paths so array entries and nested XMP structures
            // remain accessible. Show the decoded recipe instead of base64.
            var xmp=[Field]()
            CGImageMetadataEnumerateTagsUsingBlock(metadata,nil,[kCGImageMetadataEnumerateRecursively:true] as CFDictionary) {path,tag in
                guard !Task.isCancelled else{return false}
                let key=path as String
                if key=="sss:Recipe" {
                    if recipeFields.isEmpty {xmp.append(Field(key,"Unreadable Studio settings"))}
                } else if let value=CGImageMetadataTagCopyValue(tag) as? String {
                    xmp.append(Field(key,value))
                }
                return true
            }
            info.add("XMP","tag",xmp.sorted{$0.name.localizedStandardCompare($1.name) == .orderedAscending})
        }
        info.add("Full Studio recipe","slider.horizontal.3",recipeFields)
        return info
    }

    static func versionFields(_ doc:[String:Any])->[Field] {
        let studio=(doc["sss_version"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
        func number(_ key:String)->String {
            guard let n=doc[key] as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),let v=n as? Int,v>0 else{return "Unknown"}
            return String(v)
        }
        return [Field("SSS version",studio.isEmpty ? "Unknown":studio),
                Field("Recipe version",number("photo_lab_sidecar_version")),
                Field("Engine version",number("processing_engine_version"))]
    }

    private static func capture(_ props:[String:Any],_ exif:[String:Any])->[Field] {
        let tiff=props["{TIFF}"] as? [String:Any] ?? [:]
        let aux=props["{ExifAux}"] as? [String:Any] ?? [:]
        var rows=[Field]()
        func add(_ name:String,_ value:String?) {
            if let value=value?.trimmingCharacters(in:.whitespacesAndNewlines),!value.isEmpty {rows.append(Field(name,value))}
        }
        let make=(tiff["Make"] as? String ?? "").trimmingCharacters(in:.whitespaces)
        let model=tiff["Model"] as? String ?? ""
        add("Camera",model.lowercased().hasPrefix(make.lowercased()) ? model:make+" "+model)
        add("Lens",(exif["LensModel"] ?? aux["LensModel"] ?? aux["Lens"]) as? String)
        if let time=exif["DateTimeOriginal"] as? String {
            let zone=exif["OffsetTimeOriginal"] as? String ?? ""
            let day=ArchiveDay(time)?.iso ?? String(time.prefix(10))
            add("Taken",day+time.dropFirst(10)+" "+zone)
        }
        func number(_ key:String)->Double? {(exif[key] as? NSNumber)?.doubleValue}
        func display(_ n:Double)->String {n.formatted(.number.grouping(.never).precision(.fractionLength(0...3)))}
        if let focal=number("FocalLength") {add("Focal length",display(focal)+" mm")}
        if let aperture=number("FNumber"),aperture>0 {add("Aperture","ƒ/"+display(aperture))}
        if let t=number("ExposureTime"),t>0 {
            let reciprocal=(1/t).rounded()
            let fraction=t<1 && abs(reciprocal*t-1)<0.001
            add("Shutter",fraction ? "1/"+display(reciprocal)+" s":display(t)+" s")
        }
        let iso=(exif["ISOSpeedRatings"] as? [NSNumber])?.first?.doubleValue ?? number("ISOSpeed") ?? number("PhotographicSensitivity")
        if let iso {add("ISO",display(iso))}
        if let bias=number("ExposureBiasValue") {add("Compensation",display(bias)+" EV")}
        if let flash=exif["Flash"] as? Int {add("Flash",flash & 1 == 1 ? "Fired":"Did not fire")}
        if let wb=exif["WhiteBalance"] as? Int,wb==0 || wb==1 {add("White balance",wb==0 ? "Auto":"Manual")}
        return rows
    }

    static func fields(_ dictionary:[String:Any],recipe:Bool=false)->[Field] {
        var result=[Field]()
        let toneKeys=[
            "tone_in":("tone_out","tone_bezier","tone curve"),
            "toneIn":("toneOut","toneBezier","tone curve"),
            "defaultToneIn":("defaultToneOut","defaultToneBezier","default tone curve")
        ]
        func label(_ key:String)->String {
            let text=key.replacingOccurrences(of:"_",with:" ")
                .replacingOccurrences(of:"([a-z])([A-Z])",with:"$1 $2",options:.regularExpression)
            return text.prefix(1).uppercased()+text.dropFirst()
        }
        func visit(_ key:String,_ value:Any) {
            if let dict=value as? [String:Any],!dict.isEmpty {
                let prefix=key.isEmpty ? "":key+" › "
                var paired=Set<String>()
                for name in dict.keys.sorted() where !paired.contains(name) {
                    if recipe,let (output,bezier,title)=toneKeys[name],
                       let curve=ToneCurve(dict,input:name,output:output,bezier:bezier,
                                           aliases:[label(prefix+name),label(prefix+output)]) {
                        result.append(Field(label(prefix+title),curve:curve))
                        paired.insert(output)
                    } else {visit(prefix+name,dict[name]!)}
                }
                return
            }
            let title=label(key)
            if recipe,let leaf=key.components(separatedBy:" › ").last,
               ["color_coefficients","coefficients","defaultCoefficients"].contains(leaf),
               let matrix=CoefficientMatrix(value) {
                result.append(Field(title,matrix:matrix))
                return
            }
            let text:String
            switch value {
            case let bytes as Data: text="Binary data · "+bytes.count.formatted()+" bytes"
            case let array as [Any]:
                text=array.map{String(describing:$0)}.joined(separator:", ")
            case let n as NSNumber where CFGetTypeID(n)==CFBooleanGetTypeID(): text=n.boolValue ? "Yes":"No"
            case is NSNull: text="—"
            default: text=String(describing:value)
            }
            result.append(Field(title,text))
        }
        if !dictionary.isEmpty {visit("",dictionary)}
        return result
    }
}

/// During fast navigation at most one file is being inspected, including
/// while a previous read from a slow drive is still completing.
actor PhotoInfoReader {
    static let shared=PhotoInfoReader()
    func read(_ url:URL)->PhotoInfo? {
        guard !Task.isCancelled else{return nil}
        return autoreleasepool {PhotoInfo.read(url)}
    }
}
