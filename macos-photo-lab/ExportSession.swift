import Foundation

/// Export destinations and previously-created output pairs are session-local.
struct ExportSession {
    struct Target:Equatable {
        let file:String
        let sidecar:String
        var dictionary:[String:String] {["file":file,"sidecar":sidecar]}
    }
    private struct Key:Hashable {
        let source:URL
        let folder:URL
        let family:String
        let copyID:UUID?
    }
    private(set) var destination:URL?
    private var targets:[Key:Target]=[:]

    private func normalized(_ url:URL)->URL {url.resolvingSymlinksInPath().standardizedFileURL}
    mutating func chooseDestination(_ folder:URL) {destination=normalized(folder)}
    private func key(source:URL,folder:URL,family:String,copyID:UUID?)->Key {
        Key(source:normalized(source),folder:normalized(folder),family:family,copyID:copyID)
    }
    func target(source:URL,folder:URL,family:String,copyID:UUID?=nil)->Target? {
        targets[key(source:source,folder:folder,family:family,copyID:copyID)]
    }
    mutating func remember(source:URL,folder:URL,family:String,copyID:UUID?=nil,file:URL,sidecar:URL) {
        targets[key(source:source,folder:folder,family:family,copyID:copyID)]=Target(file:file.lastPathComponent,sidecar:sidecar.lastPathComponent)
    }
}
