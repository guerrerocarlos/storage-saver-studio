import Foundation

/// Resolve an exported image's settings without scanning arbitrary directories.
struct ExportedPhotoImport {
    let image:URL
    let sidecar:PhotoLabSidecar
    let useOutputReference:Bool
    private let mapped:Bool
    private let sourceBytes:Int64?
    private let sourceDigest:String?
    private let archiveDay:ArchiveDay?
    var archiveHint:String? {
        guard let archiveDay,sourceDigest != nil else{return nil}
        return archiveDay.iso+" · "+archiveDay.prefix(for:sourceName)
    }
    var sourceName:String {sidecar.sourceFile ?? ""}

    static func isExport(_ url:URL)->Bool {
        ["jpg","jpeg","avif","heic","heif"].contains(url.pathExtension.lowercased())
    }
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
    static func folderDocument(for image:URL)->[String:Any]? {
        let url=FolderPhotoDefaults.url(for:image)
        guard let data=try? Data(contentsOf:url),let doc=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any],
              let folder=doc["original_folder"] as? String,folder.hasPrefix("/"),
              doc["pipeline_preset"] is [String:Any] else{return nil}
        if let entries=doc["originals"] as? [String:Any],entries[image.lastPathComponent] == nil {return nil}
        return doc
    }
    private static func mappedRecipe(_ doc:[String:Any],entry:[String:Any])->[String:Any]? {
        if let id=entry["recipe_sha256"] as? String {
            if id == doc["preset_sha256"] as? String {return doc["pipeline_preset"] as? [String:Any]}
            return (doc["recipes"] as? [String:[String:Any]])?[id]
        }
        return (entry["pipeline_preset"] as? [String:Any]) ?? (doc["pipeline_preset"] as? [String:Any])
    }
    struct Association {
        let url:URL?
        let embedded:EmbeddedRecipe?
        let folder:[String:Any]?
        init(_ image:URL) {
            url=matchingSidecar(for:image)
            embedded=url==nil ? EmbeddedRecipe.read(image):nil
            folder=url==nil && embedded==nil ? folderDocument(for:image):nil
        }
        var exists:Bool {url != nil || embedded != nil || folder != nil}
    }
    /// Resolve only direct same-stem originals; a RAW recipe excludes JPEG
    /// companions. Two compatible matches are ambiguous, never guessed.
    static func stemSource(image:URL,folder:URL,rawOnly:Bool)throws->URL {
        let stem=image.deletingPathExtension().lastPathComponent
        let raws:Set<String>=["cr2","cr3","dng","nef","nrw","arw","raf","orf","rw2","pef","srw","gpr"]
        let root=folder.resolvingSymlinksInPath()
        let files=try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey],options:[.skipsHiddenFiles])
        let matches=files.filter {u in
            guard u.deletingPathExtension().lastPathComponent.compare(stem,options:[.caseInsensitive]) == .orderedSame,
                  raws.contains(u.pathExtension.lowercased()) || (!rawOnly && PhotoSource.isRendered(u)),
                  u.resolvingSymlinksInPath() != image.resolvingSymlinksInPath(),
                  let values=try? u.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),
                  values.isRegularFile==true,values.isSymbolicLink != true else{return false}
            return true
        }
        guard matches.count==1,let first=matches.first else{throw failure(matches.isEmpty ? "No matching original in Default Origin for "+stem : "Multiple compatible originals in Default Origin for "+stem)}
        return first
    }
    init(image:URL,association:Association?=nil,meter:((URL,[String:Any])throws->[String:Any])?=nil) throws {
        self.image=image.standardizedFileURL
        let settings=association ?? Association(image)
        let url=settings.url,embedded=settings.embedded
        let data=try url.map({try Data(contentsOf:$0)}) ?? embedded?.data
        let doc=try data.flatMap{try JSONSerialization.jsonObject(with:$0) as? [String:Any]}
        if let document=doc ?? settings.folder {try RecipeVersions.validate(document)}
        sourceDigest=embedded?.digest ?? doc?["source_sha256"] as? String
        archiveDay=ArchiveDay(doc?["source_archive_date"] as? String)
        let bytes=embedded?.sourceBytes ?? (doc?["source_bytes"] as? NSNumber)?.int64Value
        if let data {
            if let decoded=try? JSONDecoder().decode(PhotoLabSidecar.self,from:data) {
                sidecar=decoded;useOutputReference=false;mapped=false;sourceBytes=bytes
            } else {
                guard let doc,
                      doc["photo_lab_sidecar_version"] as? Int==RecipeVersions.schema,
                      let preset=doc["pipeline_preset"] as? [String:Any],
                      let name=doc["source_file"] as? String else{throw Self.failure("Invalid export settings.")}
                let receipt=doc["export_result"] as? [String:Any]
                let state=try FolderPhotoDefaults.recipeSnapshot(preset,meter:receipt?["auto_exposure"] as? [String:Any],requireMeter:true)
                sidecar=PhotoLabSidecar(photoLabSidecarVersion:RecipeVersions.schema,editorSettings:state,sourceFile:name,sourcePath:doc["source_path"] as? String,outputFile:doc["output_file"] as? String,virtualCopy:nil)
                useOutputReference=true;mapped=false;sourceBytes=bytes
            }
        } else if let doc=settings.folder,
                  let folder=doc["original_folder"] as? String,folder.hasPrefix("/"),
                  let entry=(doc["originals"] as? [String:Any])?[image.lastPathComponent] as? [String:Any],
                  let relative=entry["source"] as? String,
                  !relative.hasPrefix("/"),!relative.isEmpty,
                  relative.split(separator:"/",omittingEmptySubsequences:false).allSatisfy({!$0.isEmpty && $0 != "." && $0 != ".."}),
                  let preset=Self.mappedRecipe(doc,entry:entry) {
            let root=URL(fileURLWithPath:folder,isDirectory:true).standardizedFileURL
            let source=root.appendingPathComponent(relative).standardizedFileURL
            guard source.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path+"/") else{throw Self.failure("Original path escapes its recorded folder.")}
            let state=try FolderPhotoDefaults.recipeSnapshot(preset,meter:entry["auto_exposure"] as? [String:Any],requireMeter:true)
            sidecar=PhotoLabSidecar(photoLabSidecarVersion:RecipeVersions.schema,editorSettings:state,sourceFile:source.lastPathComponent,sourcePath:source.path,outputFile:image.lastPathComponent,virtualCopy:nil)
            useOutputReference=true;mapped=true;sourceBytes=(entry["source_bytes"] as? NSNumber)?.int64Value
        } else if let doc=settings.folder,doc["originals"]==nil,
                  let folder=doc["original_folder"] as? String,
                  let preset=doc["pipeline_preset"] as? [String:Any] {
            let rawOnly=preset["raw_options"] is [String:Any]
            let source=try Self.stemSource(image:image,folder:URL(fileURLWithPath:folder,isDirectory:true),rawOnly:rawOnly)
            let adaptive=(preset["auto_exposure"] as? [String:Any])?["creative"] as? Bool == true
            let measured=adaptive ? try meter?(source,preset):nil
            let state=try FolderPhotoDefaults.recipeSnapshot(preset,meter:measured,requireMeter:true)
            sidecar=PhotoLabSidecar(photoLabSidecarVersion:RecipeVersions.schema,editorSettings:state,sourceFile:source.lastPathComponent,sourcePath:source.path,outputFile:image.lastPathComponent,virtualCopy:nil)
            useOutputReference=true;mapped=true;sourceBytes=nil
        } else {throw Self.failure("No matching settings file: "+Self.sidecarURL(for:image).lastPathComponent)}
        guard sidecar.photoLabSidecarVersion==RecipeVersions.schema,
              let name=sidecar.sourceFile,!name.isEmpty,name==URL(fileURLWithPath:name).lastPathComponent else {
            throw Self.failure("The settings do not identify an original source photo.")
        }
    }
    static func failure(_ message:String)->NSError {
        NSError(domain:"PhotoLab",code:12,userInfo:[NSLocalizedDescriptionKey:message])
    }
    // organize-backups appends __2, __3, etc. on name collisions. Only
    // allow alternate names when the exact original bytes can be verified.
    private func matchesName(_ url:URL)->Bool {
        if url.lastPathComponent==sourceName {return true}
        let name=sourceName as NSString
        let prefix=name.deletingPathExtension+"__"
        let stem=url.deletingPathExtension().lastPathComponent
        guard sourceDigest != nil,url.pathExtension==name.pathExtension,stem.hasPrefix(prefix) else{return false}
        let suffix=stem.dropFirst(prefix.count)
        return !suffix.isEmpty && suffix.allSatisfy{$0.isNumber}
    }
    func matchesSource(_ url:URL)->Bool {
        guard matchesName(url),url.resolvingSymlinksInPath() != image.resolvingSymlinksInPath(),
              let values=try? url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey]),values.isRegularFile==true else{return false}
        if let sourceBytes,values.fileSize.map({Int64($0)}) != sourceBytes {return false}
        if let sourceDigest {return (try? EmbeddedRecipe.fingerprint(url))==sourceDigest}
        return true
    }
    /// Prefer the recorded path, then the exact known export association,
    /// then unambiguous same-name originals from the carousel or nearby.
    func resolve(known:[URL],associated:[URL],archive:OriginalArchive?=nil)->URL? {
        if let path=sidecar.sourcePath,path.hasPrefix("/") {
            let url=URL(fileURLWithPath:path).standardizedFileURL
            if matchesSource(url) {return url}
        }
        if mapped {return nil} // Never silently substitute another same-named original.
        func candidates(_ urls:[URL])->Set<URL> {
            Set(urls.filter{$0.lastPathComponent==sourceName}.map{$0.standardizedFileURL}).filter{matchesSource($0)}
        }
        let linked=candidates(associated)
        if linked.count==1 {return linked.first}
        let nearby=image.deletingLastPathComponent().appendingPathComponent(sourceName)
        let options=candidates(known+[nearby])
        if !options.isEmpty {return options.count==1 ? options.first:nil}
        guard let archive else{return nil}
        return locate(in:archive)
    }
    func locate(in archive:OriginalArchive)->URL? {
        guard let archiveDay,sourceDigest != nil else{return nil}
        let files=archive.files(day:archiveDay,name:sourceName,matching:matchesName)
        let matches=files.filter(matchesSource)
        return matches.count==1 ? matches.first:nil
    }
    var state:PhotoEditState {
        var snapshot=sidecar.editorSettings
        snapshot.advanced.migrateCurves()
        snapshot.advanced.syncFavorites(hdrStrength:snapshot.controls.hdr)
        return PhotoEditState(controls:snapshot.controls,advanced:snapshot.advanced,
            profile:UnsavedSettings.selectionID,editTouched:snapshot.editTouched,curvesTouched:snapshot.curvesTouched)
    }
}

/// One background reopen batch shares directory listings. Inspect just the
/// archive root, the matching year and matching date/format directories.
final class OriginalArchive {
    private let roots:Set<URL>
    private var listings:[URL:[URL]]=[:]

    init(roots:[URL]) {self.roots=Set(roots.map{$0.standardizedFileURL})}

    private func children(_ directory:URL)->[URL] {
        if let cached=listings[directory] {return cached}
        let urls=(try? FileManager.default.contentsOfDirectory(at:directory,
            includingPropertiesForKeys:[.isSymbolicLinkKey,.isDirectoryKey],options:.skipsHiddenFiles)) ?? []
        listings[directory]=urls
        return urls
    }

    func files(day:ArchiveDay,name:String,matching:(URL)->Bool)->Set<URL> {
        let prefix=day.prefix(for:name)
        func isFolder(_ url:URL)->Bool {
            let values=try? url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            return values?.isDirectory==true && values?.isSymbolicLink==false
        }
        func isDay(_ url:URL)->Bool {
            let label=url.lastPathComponent
            return label==prefix || label.hasPrefix(prefix+"_")
        }
        var daily=Set<URL>()
        for root in roots {
            if isDay(root) {daily.insert(root);continue}
            for folder in children(root) {
                if isDay(folder),isFolder(folder) {daily.insert(folder)}
                if folder.lastPathComponent==day.year,isFolder(folder) {
                    daily.formUnion(children(folder).filter{isDay($0) && isFolder($0)})
                }
            }
        }
        var results=Set<URL>()
        for folder in daily {
            for file in children(folder) where matching(file) && (try? file.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink)==false {
                results.insert(file.standardizedFileURL)
            }
        }
        return results
    }
}
