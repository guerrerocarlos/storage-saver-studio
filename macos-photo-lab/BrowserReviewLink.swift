import Foundation

/// A browser link is only an instruction to open two existing local photos.
/// It cannot set adjustments, save/export, fetch remote URLs or run commands.
struct BrowserReviewLink {
    let raw:URL
    let processed:URL
    init?(_ url:URL) {
        guard let c=URLComponents(url:url,resolvingAgainstBaseURL:false),
              c.scheme=="sss",c.host=="review",c.path.isEmpty,c.user==nil,c.password==nil,
              c.port==nil,c.fragment==nil,let items=c.queryItems,items.count==2,
              let raw=items.first(where:{$0.name=="raw"})?.value,
              let processed=items.first(where:{$0.name=="processed"})?.value,
              let r=Self.local(raw,extensions:["cr2","cr3","dng","nef","arw","raf","raw"]),
              let p=Self.local(processed,extensions:["jpg","jpeg","avif","heic","heif","png","tif","tiff","webp"]),r != p else{return nil}
        self.raw=r;self.processed=p
    }
    private static func local(_ path:String,extensions:Set<String>)->URL? {
        guard path.hasPrefix("/"),!path.hasPrefix("//"),!path.contains("\0") else{return nil}
        let url=URL(fileURLWithPath:path).standardizedFileURL
        guard extensions.contains(url.pathExtension.lowercased()),
              url.resolvingSymlinksInPath()==url,
              let v=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),
              v.isRegularFile==true,v.isSymbolicLink != true else{return nil}
        return url
    }
}
