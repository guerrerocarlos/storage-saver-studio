import Foundation
@main struct Test {
    static func main() throws {
        let root=FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:root)}
        let raw=root.appendingPathComponent("A & B.CR3"),jpeg=root.appendingPathComponent("A # B.jpg")
        try Data([0]).write(to:raw);try Data([0]).write(to:jpeg)
        func link(_ a:String,_ b:String)->URL {
            var c=URLComponents();c.scheme="sss";c.host="review";c.queryItems=[URLQueryItem(name:"raw",value:a),URLQueryItem(name:"processed",value:b)];return c.url!
        }
        let pair=BrowserReviewLink(link(raw.path,jpeg.path))
        precondition(pair?.raw==raw && pair?.processed==jpeg)
        let avif=root.appendingPathComponent("edited.avif")
        try Data([1]).write(to:avif)
        precondition(BrowserReviewLink(link(raw.path,avif.path))?.processed==avif)
        precondition(BrowserReviewLink(link("https://example.com/a.cr3",jpeg.path))==nil)
        precondition(BrowserReviewLink(link(jpeg.path,raw.path))==nil)
        precondition(BrowserReviewLink(link(raw.path,root.appendingPathComponent("missing.jpg").path))==nil)
        let symlink=root.appendingPathComponent("symlink.jpg");try FileManager.default.createSymbolicLink(at:symlink,withDestinationURL:jpeg)
        precondition(BrowserReviewLink(link(raw.path,symlink.path))==nil)
        precondition(BrowserReviewLink(URL(string:"sss://export?raw=x&processed=y")!)==nil)
        print("Browser review link tests passed")
    }
}
