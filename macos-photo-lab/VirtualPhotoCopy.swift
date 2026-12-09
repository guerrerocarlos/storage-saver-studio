import Foundation

/// Stable identity for a virtual edit of a source photo. The original file is
/// shared; the creation timestamp and ID keep output names independent.
struct VirtualPhotoCopy:Codable,Equatable,Hashable {
    let id:UUID
    let createdAt:Date
    init(id:UUID=UUID(),createdAt:Date=Date()) {
        self.id=id;self.createdAt=createdAt
    }
    private static let timestampFormatter:DateFormatter = {
        let formatter=DateFormatter()
        formatter.locale=Locale(identifier:"en_US_POSIX")
        formatter.timeZone=TimeZone(secondsFromGMT:0)
        formatter.calendar=Calendar(identifier:.gregorian)
        formatter.dateFormat="yyyyMMdd-HHmmss-SSS"
        return formatter
    }()
    var suffix:String {
        "-edit-"+Self.timestampFormatter.string(from:createdAt)+"-"+id.uuidString.prefix(8).lowercased()
    }
    func stem(for source:URL)->String {source.deletingPathExtension().lastPathComponent+suffix}
    func displayName(for source:URL)->String {
        stem(for:source)+(source.pathExtension.isEmpty ? "":"."+source.pathExtension)
    }
}
