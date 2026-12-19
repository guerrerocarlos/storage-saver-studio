import Foundation
import ImageIO

/// An archive folder represents a calendar day at capture, not an instant
/// converted to the timezone of the Mac opening the export.
struct ArchiveDay: Equatable {
    let iso:String
    var year:String {String(iso.prefix(4))}
    var short:String {String(iso.dropFirst(2)).replacingOccurrences(of:"-",with:"")}

    init?(_ text:String?) {
        guard let text else{return nil}
        let bytes=Array(text.utf8.prefix(11))
        guard bytes.count>=10,bytes.count==10 || bytes[10]==32 || bytes[10]==84,
              [45,58].contains(bytes[4]),[45,58].contains(bytes[7]) else{return nil}
        let digits=bytes[0..<4]+bytes[5..<7]+bytes[8..<10]
        guard digits.allSatisfy({(48...57).contains($0)}) else{return nil}
        let value=String(decoding:digits,as:UTF8.self)
        guard let y=Int(value.prefix(4)),y>0,let m=Int(value.dropFirst(4).prefix(2)),let d=Int(value.suffix(2)),
              DateComponents(calendar:Calendar(identifier:.gregorian),timeZone:TimeZone(secondsFromGMT:0),year:y,month:m,day:d).isValidDate else{return nil}
        iso=String(format:"%04d-%02d-%02d",y,m,d)
    }

    func prefix(for name:String)->String {
        short+"_"+(name as NSString).pathExtension.uppercased()
    }
}

enum OriginalDates {
    static let xmpNames=[
        ("source_created_at","SourceCreatedAt"),("source_modified_at","SourceModifiedAt"),
        ("source_archive_date","SourceArchiveDate"),("source_archive_date_basis","SourceArchiveDateBasis")
    ]

    static func fields(for url:URL,exif:[String:Any],entries:[Int:Data],packets:[CGImageMetadata])->[String:String] {
        // URL resource values can stay cached across saves of the same source.
        let attrs=try? FileManager.default.attributesOfItem(atPath:url.path)
        let modified=attrs?[.modificationDate] as? Date
        let formatter=ISO8601DateFormatter()
        formatter.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
        var result=[String:String]()
        if let created=attrs?[.creationDate] as? Date {result["source_created_at"]=formatter.string(from:created)}
        if let modified {result["source_modified_at"]=formatter.string(from:modified)}

        // Same precedence as photos-by-yymmdd. LibRaw's collected ASCII
        // entries include a type byte and trailing NUL.
        func entry(_ id:Int)->String? {
            guard let data=entries[id],data.first==2 else{return nil}
            return String(decoding:data.dropFirst().prefix(while:{$0 != 0}),as:UTF8.self)
        }
        let tags:[(String,[String?],[String])]=[
            ("DateTimeOriginal",[entry(0x9003),exif["DateTimeOriginal"] as? String],["exif:DateTimeOriginal"]),
            ("CreationDate",[exif["CreationDate"] as? String],["xmpDM:creationDate"]),
            ("CreateDate",[entry(0x9004),exif["DateTimeDigitized"] as? String,exif["CreateDate"] as? String],["xmp:CreateDate"]),
            ("MediaCreateDate",[exif["MediaCreateDate"] as? String],[]),
            ("TrackCreateDate",[exif["TrackCreateDate"] as? String],[])
        ]
        for (tag,values,paths) in tags {
            let days=values.compactMap(ArchiveDay.init)
            let day=days.first ?? packets.lazy.compactMap { packet in
                paths.lazy.compactMap { path in
                    ArchiveDay(CGImageMetadataCopyStringValueWithPath(packet,nil,path as CFString) as String?)
                }.first
            }.first
            if let day {
                result["source_archive_date"]=day.iso
                result["source_archive_date_basis"]=tag
                return result
            }
        }
        if let modified {
            var calendar=Calendar(identifier:.gregorian)
            calendar.timeZone = .current
            let local=calendar.dateComponents([.year,.month,.day],from:modified)
            if let year=local.year,let month=local.month,let day=local.day {
                result["source_archive_date"]=String(format:"%04d-%02d-%02d",year,month,day)
                result["source_archive_date_basis"]="modified"
            }
        }
        return result
    }
}
