import Foundation

/// Resolve an exported image's sidecar without scanning arbitrary directories.
struct ExportedPhotoImport {
    let image:URL
    let sidecar:PhotoLabSidecar
    var sourceName:String {sidecar.sourceFile ?? ""}

    static func isExport(_ url:URL)->Bool {
        ["jpg","jpeg","heic","heif"].contains(url.pathExtension.lowercased())
    }
    static func sidecarURL(for image:URL)->URL {
        image.deletingLastPathComponent().appendingPathComponent(".photolab",isDirectory:true)
            .appendingPathComponent(image.lastPathComponent+".photolab.json")
    }
    init(image:URL) throws {
        self.image=image.standardizedFileURL
        let preferred=Self.sidecarURL(for:image)
        let legacy=image.deletingPathExtension().appendingPathExtension("photolab.json")
        let legacyHidden=preferred.deletingLastPathComponent().appendingPathComponent(legacy.lastPathComponent)
        guard let url=[preferred,legacyHidden,legacy].first(where:{FileManager.default.fileExists(atPath:$0.path)}) else {
            throw Self.failure("No matching settings file: "+preferred.lastPathComponent)
        }
        sidecar=try JSONDecoder().decode(PhotoLabSidecar.self,from:Data(contentsOf:url))
        guard sidecar.photoLabSidecarVersion==1,
              let name=sidecar.sourceFile,!name.isEmpty,name==URL(fileURLWithPath:name).lastPathComponent,
              !Self.isExport(URL(fileURLWithPath:name)) else {
            throw Self.failure("The settings do not identify an original RAW photo.")
        }
    }
    static func failure(_ message:String)->NSError {
        NSError(domain:"PhotoLab",code:12,userInfo:[NSLocalizedDescriptionKey:message])
    }
    func matchesSource(_ url:URL)->Bool {
        url.lastPathComponent==sourceName &&
            (try? url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile)==true
    }
    /// Prefer the recorded path, then the exact known export association,
    /// then unambiguous same-name originals from the carousel or nearby.
    func resolve(known:[URL],associated:[URL])->URL? {
        if let path=sidecar.sourcePath,path.hasPrefix("/") {
            let url=URL(fileURLWithPath:path).standardizedFileURL
            if matchesSource(url) {return url}
        }
        func candidates(_ urls:[URL])->Set<URL> {
            Set(urls.map{$0.standardizedFileURL}.filter{matchesSource($0)})
        }
        let linked=candidates(associated)
        if linked.count==1 {return linked.first}
        let nearby=image.deletingLastPathComponent().appendingPathComponent(sourceName)
        let options=candidates(known+[nearby])
        return options.count==1 ? options.first:nil
    }
    var state:PhotoEditState {
        var snapshot=sidecar.editorSettings
        snapshot.advanced.migrateCurves()
        snapshot.advanced.syncFavorites(hdrStrength:snapshot.controls.hdr)
        return PhotoEditState(controls:snapshot.controls,advanced:snapshot.advanced,
            profile:UnsavedSettings.selectionID,editTouched:snapshot.editTouched,curvesTouched:snapshot.curvesTouched)
    }
}
