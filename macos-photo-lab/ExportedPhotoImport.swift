import Foundation

/// Resolve an exported image's sidecar without scanning arbitrary directories.
struct ExportedPhotoImport {
    let image:URL
    let sidecar:PhotoLabSidecar
    var sourceName:String {sidecar.sourceFile ?? ""}

    static func isExport(_ url:URL)->Bool {
        ["jpg","jpeg","heic","heif"].contains(url.pathExtension.lowercased())
    }
    static func isJPEGSource(_ url:URL)->Bool {["jpg","jpeg"].contains(url.pathExtension.lowercased())}
    static func isSettingsFile(_ url:URL)->Bool {
        let name=url.lastPathComponent.lowercased()
        return name.hasSuffix(".sss.json") || name.hasSuffix(".photolab.json") || name=="settings.json" || url.pathExtension.lowercased()=="photolab"
    }
    static func sidecarURL(for image:URL)->URL {
        image.deletingLastPathComponent().appendingPathComponent(".sss",isDirectory:true)
            .appendingPathComponent(image.lastPathComponent+".sss.json")
    }
    static func matchingSidecar(for image:URL)->URL? {
        let preferred=sidecarURL(for:image)
        let parent=image.deletingLastPathComponent()
        let legacyFolder=parent.appendingPathComponent(".photolab",isDirectory:true)
        let newFolder=preferred.deletingLastPathComponent()
        let fullLegacy=image.lastPathComponent+".photolab.json"
        let stem=image.deletingPathExtension().lastPathComponent
        let exact=[preferred,newFolder.appendingPathComponent(fullLegacy),legacyFolder.appendingPathComponent(fullLegacy),parent.appendingPathComponent(fullLegacy)]
        if let match=exact.first(where:{FileManager.default.fileExists(atPath:$0.path)}) {return match}
        // Stem-only legacy files may belong to the sibling output format.
        // Never treat default.sss.json as the sidecar of default.jpg.
        let candidates=[newFolder.appendingPathComponent(stem+".photolab.json"),legacyFolder.appendingPathComponent(stem+".photolab.json"),parent.appendingPathComponent(stem+".photolab.json")]
        return candidates.first {url in
            guard FileManager.default.fileExists(atPath:url.path) else{return false}
            if let data=try? Data(contentsOf:url),
               let object=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any],
               let name=object["output_file"] as? String,
               !name.isEmpty {
                return URL(fileURLWithPath:name).pathExtension.lowercased()==image.pathExtension.lowercased()
            }
            return true
        }
    }
    init(image:URL) throws {
        self.image=image.standardizedFileURL
        guard let url=Self.matchingSidecar(for:image) else {
            throw Self.failure("No matching settings file: "+Self.sidecarURL(for:image).lastPathComponent)
        }
        sidecar=try JSONDecoder().decode(PhotoLabSidecar.self,from:Data(contentsOf:url))
        guard sidecar.photoLabSidecarVersion==1,
              let name=sidecar.sourceFile,!name.isEmpty,name==URL(fileURLWithPath:name).lastPathComponent,
              (!Self.isExport(URL(fileURLWithPath:name)) || Self.isJPEGSource(URL(fileURLWithPath:name))) else {
            throw Self.failure("The settings do not identify an original source photo.")
        }
    }
    static func failure(_ message:String)->NSError {
        NSError(domain:"PhotoLab",code:12,userInfo:[NSLocalizedDescriptionKey:message])
    }
    func matchesSource(_ url:URL)->Bool {
        url.resolvingSymlinksInPath() != image.resolvingSymlinksInPath() && url.lastPathComponent==sourceName &&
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
