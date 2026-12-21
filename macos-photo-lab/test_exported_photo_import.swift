import Foundation

@main struct ExportedPhotoImportTests {
    static func main() throws {
        let fm=FileManager.default
        let dir=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? fm.removeItem(at:dir)}
        let a=dir.appendingPathComponent("a"),b=dir.appendingPathComponent("b")
        try fm.createDirectory(at:a,withIntermediateDirectories:true)
        try fm.createDirectory(at:b,withIntermediateDirectories:true)
        let raw=a.appendingPathComponent("photo.CR3"),other=b.appendingPathComponent("photo.CR3")
        try Data([1]).write(to:raw);try Data([2]).write(to:other)
        precondition(ArchiveDay("2025-02-29")==nil && ArchiveDay("0000:00:00")==nil)
        precondition(ArchiveDay("1996:02:29 23:31:45")?.prefix(for:"name.Jpeg")=="960229_JPEG")
        let captured=OriginalDates.fields(for:raw,exif:["DateTimeOriginal":"2024-02-29T00:15:00+13:00",
            "DateTimeDigitized":"2024:03:01 00:00:00"],entries:[:],packets:[])
        precondition(captured["source_archive_date"]=="2024-02-29" && captured["source_archive_date_basis"]=="DateTimeOriginal")
        let digitized=OriginalDates.fields(for:raw,exif:["DateTimeOriginal":"2023:02:29 00:00:00",
            "DateTimeDigitized":"2023:03:01 00:00:00"],entries:[:],packets:[])
        precondition(digitized["source_archive_date"]=="2023-03-01")
        let modified=Calendar(identifier:.gregorian).date(from:DateComponents(year:2021,month:9,day:7,hour:23,minute:59))!
        try fm.setAttributes([.modificationDate:modified],ofItemAtPath:raw.path)
        let fallback=OriginalDates.fields(for:raw,exif:[:],entries:[:],packets:[])
        precondition(fallback["source_archive_date"]=="2021-09-07" && fallback["source_archive_date_basis"]=="modified")
        let iso=ISO8601DateFormatter();iso.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
        precondition(fallback["source_modified_at"]==iso.string(from:modified))
        let ordinary=dir.appendingPathComponent("ordinary.JPG")
        precondition(PhotoSource.isRendered(ordinary) && ExportedPhotoImport.matchingSidecar(for:ordinary)==nil)
        for ext in ["HEIC","heif","avif","PNG","tiff","webp","bmp","gif"] {
            let photo=dir.appendingPathComponent("photo."+ext)
            precondition(PhotoSource.isPhoto(photo) && PhotoSource.isRendered(photo))
        }
        for ext in ["dng","cr3","arw","raf","nef","ORF","MOS","x3f"] {
            let photo=dir.appendingPathComponent("photo."+ext)
            precondition(PhotoSource.isPhoto(photo) && !PhotoSource.isRendered(photo))
        }
        let nonPhotos=["movie.MOV","movie.mp4","movie.mkv","clip.r3d","audio.mp3","document.pdf","notes.txt","settings.sss.json","archive.zip","unknown"].map {
            dir.appendingPathComponent($0)
        }
        let mixed=[nonPhotos[0],raw]+nonPhotos.dropFirst()+[ordinary]
        precondition(mixed.filter(PhotoSource.isPhoto)==[raw,ordinary])
        precondition(!PhotoSource.isPhoto(URL(string:"https://example.com/photo.jpg")!))
        print("Mixed import keeps RAW and rendered photos and skips videos and other non-photo files")
        let image=dir.appendingPathComponent("photo-20261208-123456.AVIF")
        let sidecar=ExportedPhotoImport.sidecarURL(for:image)
        precondition(sidecar.deletingLastPathComponent().lastPathComponent==".sss")
        try fm.createDirectory(at:sidecar.deletingLastPathComponent(),withIntermediateDirectories:false)
        precondition(sidecar.lastPathComponent=="photo-20261208-123456.AVIF.sss.json")
        precondition(ExportedPhotoImport.isExport(image))
        var controls=Controls();controls.exposure=0.5
        let settings=UnsavedSettings(controls:controls,advanced:.defaults,editTouched:true,curvesTouched:false)
        var json:[String:Any]=["photo_lab_sidecar_version":1,"source_file":raw.lastPathComponent,
            "editor_settings":try JSONSerialization.jsonObject(with:JSONEncoder().encode(settings))]
        let adjacent=image.deletingPathExtension().appendingPathExtension("photolab.json")
        func write(to url:URL) throws {try JSONSerialization.data(withJSONObject:json).write(to:url)}
        try write(to:adjacent)
        let legacy=try ExportedPhotoImport(image:image)
        precondition(legacy.resolve(known:[raw],associated:[])==raw.standardizedFileURL)
        precondition(legacy.resolve(known:[raw,other],associated:[])==nil)
        precondition(legacy.resolve(known:[raw,other],associated:[other])==other.standardizedFileURL)
        precondition(legacy.state.controls.exposure==0.5)
        json["sss_version"]="99.0.0"
        json["processing_engine_version"]=1
        try write(to:adjacent)
        let compatible=try ExportedPhotoImport(image:image)
        precondition(compatible.sidecar.editorSettings==legacy.sidecar.editorSettings)
        json["processing_engine_version"]=2
        try write(to:adjacent)
        precondition((try? ExportedPhotoImport(image:image))==nil)
        precondition((try? FolderPhotoDefaults.decode(Data(contentsOf:adjacent)))==nil)
        json.removeValue(forKey:"processing_engine_version")
        json.removeValue(forKey:"sss_version")
        try write(to:adjacent)
        let hiddenLegacy=sidecar.deletingLastPathComponent().appendingPathComponent(adjacent.lastPathComponent)
        json["source_path"]=raw.path;try write(to:hiddenLegacy)
        let hidden=try ExportedPhotoImport(image:image)
        precondition(hidden.resolve(known:[],associated:[])==raw.standardizedFileURL)
        let legacyFolder=dir.appendingPathComponent(".photolab",isDirectory:true)
        try fm.createDirectory(at:legacyFolder,withIntermediateDirectories:false)
        let previousFull=legacyFolder.appendingPathComponent(image.lastPathComponent+".photolab.json")
        try write(to:previousFull)
        precondition(ExportedPhotoImport.matchingSidecar(for:image)==previousFull)
        try write(to:sidecar)
        let jpeg=image.deletingPathExtension().appendingPathExtension("jpg")
        var jpegControls=controls;jpegControls.exposure = -0.7
        let jpegSettings=UnsavedSettings(controls:jpegControls,advanced:.defaults,editTouched:true,curvesTouched:false)
        json["editor_settings"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(jpegSettings))
        let jpegSidecar=ExportedPhotoImport.sidecarURL(for:jpeg)
        precondition(jpegSidecar.lastPathComponent=="photo-20261208-123456.jpg.sss.json")
        try write(to:jpegSidecar)
        let jpegImport=try ExportedPhotoImport(image:jpeg)
        precondition(jpegImport.state.controls.exposure == -0.7)
        precondition(ExportedPhotoImport.matchingSidecar(for:image)==sidecar)
        let modern=try ExportedPhotoImport(image:image)
        precondition(modern.resolve(known:[],associated:[])==raw.standardizedFileURL)
        precondition(modern.state.controls.exposure==0.5)
        try fm.removeItem(at:raw)
        precondition(modern.resolve(known:[other],associated:[])==other.standardizedFileURL)
        var filmstrip=FilmstripSession<PhotoEditState>()
        var initial=legacy.state;initial.controls.exposure=0
        do {
            var photos=FilmstripSession<PhotoEditState>(inherit:{ $0.inheritedEdits })
            var disabled=initial
            disabled.advanced.autoBright=false
            disabled.controls.exposure=0.7
            let keys=photos.append([raw,other],initialState:disabled).ids
            photos.applyImportedState(disabled,to:keys[0],at:0)
            let history=EditHistory<PhotoEditState>()
            let saved=photos.select(keys[0],storing:initial,history:history)
            precondition(saved?.state.advanced.autoBright==false)
            let batch=photos.exportItems(activeState:disabled,scope:.all)
            precondition(!batch[0].state.advanced.autoBright && batch[1].state.advanced.autoBright)
            let fresh=photos.select(keys[1],storing:disabled,history:history)!
            precondition(fresh.state.advanced.autoBright && fresh.state.controls.exposure==0.7)
            let returned=photos.select(keys[0],storing:fresh.state,history:history)
            precondition(returned?.state.advanced.autoBright==false)
            let reset=disabled.resettingAdjustments(profile:nil)
            let rawOptions=reset.advanced.dictionary["raw_options"] as! [String:Any]
            precondition(AdvancedSettings.defaults.autoBright && rawOptions["auto_bright"] as? Bool==true)
        }
        let id=filmstrip.append([other],initialState:initial).ids[0]
        filmstrip.applyImportedState(legacy.state,to:id,at:0)
        let selected=filmstrip.select(id,storing:initial,history:EditHistory<PhotoEditState>())
        precondition(selected?.state.controls.exposure==0.5)
        let copy=VirtualPhotoCopy(createdAt:Date(timeIntervalSince1970:1_765_000_000.123))
        let copyImage=dir.appendingPathComponent(copy.stem(for:other)+".jpg")
        json["virtual_copy"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(copy))
        try write(to:ExportedPhotoImport.sidecarURL(for:copyImage))
        let copyImport=try ExportedPhotoImport(image:copyImage)
        precondition(copyImport.sidecar.virtualCopy==copy)
        let copyID=filmstrip.appendVariants([(other,copyImport.sidecar.virtualCopy)],initialState:initial).ids[0]
        precondition(copyID != id)
        filmstrip.applyImportedState(copyImport.state,to:copyID,at:1)
        precondition(filmstrip.entries.first(where:{$0.id==id})?.state.controls.exposure==0.5)
        precondition(filmstrip.entries.first(where:{$0.id==copyID})?.state.controls.exposure == -0.7)
        precondition(filmstrip.appendVariants([(other,copyImport.sidecar.virtualCopy)],initialState:initial).ids==[copyID])
        json.removeValue(forKey:"virtual_copy")
        let unrelated=image.deletingLastPathComponent().appendingPathComponent("unrelated.JPG")
        let unrelatedLegacy=sidecar.deletingLastPathComponent().appendingPathComponent("unrelated.photolab.json")
        json["output_file"]="unrelated.avif";try write(to:unrelatedLegacy)
        precondition(ExportedPhotoImport.matchingSidecar(for:unrelated)==nil)
        json.removeValue(forKey:"output_file")
        let ordinarySource=a.appendingPathComponent("ordinary.JPG")
        try Data([3]).write(to:ordinarySource)
        json["source_file"]=ordinarySource.lastPathComponent;json["source_path"]=ordinarySource.path
        let compressed=dir.appendingPathComponent("ordinary.jpg")
        try write(to:ExportedPhotoImport.sidecarURL(for:compressed))
        let reopenedJPEG=try ExportedPhotoImport(image:compressed)
        precondition(reopenedJPEG.resolve(known:[],associated:[])==ordinarySource.standardizedFileURL)
        precondition(!reopenedJPEG.matchesSource(compressed))
        var rawEdit=legacy.state;rawEdit.advanced.jpegQuality=63;rawEdit.advanced.longEdge=2048
        rawEdit.controls.exposure=1;rawEdit.advanced.baselineProfile="learned"
        let neutral=rawEdit.compressionDefaults
        precondition(neutral.controls==Controls() && neutral.advanced.isDefault && !neutral.advanced.outputIsHDR)
        precondition(neutral.advanced.jpegQuality==63 && neutral.advanced.longEdge==2048)
        let defaultsFile=FolderPhotoDefaults.url(for:other)
        try fm.createDirectory(at:defaultsFile.deletingLastPathComponent(),withIntermediateDirectories:false)
        try CompactPhotoSettings.encode(settings).write(to:defaultsFile)
        let folderSnapshot=try FolderPhotoDefaults.load(for:other)
        precondition(folderSnapshot?.controls.exposure==0.5)
        let sibling=b.appendingPathComponent("sibling.CR3")
        let siblingSnapshot=try FolderPhotoDefaults.load(for:sibling);precondition(siblingSnapshot==folderSnapshot)
        let otherSnapshot=try FolderPhotoDefaults.load(for:ordinary);precondition(otherSnapshot==nil)
        let defaultPhoto=b.appendingPathComponent("default.jpg")
        precondition(ExportedPhotoImport.matchingSidecar(for:defaultPhoto)==nil)
        let fullDefault=try JSONEncoder().encode(settings)
        let decodedDefault=try FolderPhotoDefaults.decode(fullDefault);precondition(decodedDefault==settings)
        let defaultState=FolderPhotoDefaults.state(folderSnapshot!)
        let firstDefault=filmstrip.append([sibling],initialState:initial).ids[0]
        filmstrip.applyImportedState(defaultState,to:firstDefault,at:0)
        let openedDefault=filmstrip.select(firstDefault,storing:initial,history:EditHistory<PhotoEditState>())
        precondition(openedDefault?.state.controls.exposure==0.5)
        // A numeric storage-saver output maps to its exact original and
        // measured per-image adaptive exposure through folder defaults.
        let output=dir.appendingPathComponent("output"),originals=dir.appendingPathComponent("originals")
        try fm.createDirectory(at:output,withIntermediateDirectories:true)
        try fm.createDirectory(at:originals,withIntermediateDirectories:true)
        let source=originals.appendingPathComponent("capture.DNG")
        try Data([1,2,3]).write(to:source)
        let result=output.appendingPathComponent("137.jpg");try Data([4]).write(to:result)
        let recipe:[String:Any]=["tone_in":[0.0,1.0],"tone_out":[0.0,1.0],"color_coefficients":Array(repeating:[0.0,0.0,0.0],count:13),"raw_options":["auto_bright":true,"demosaic":0],"auto_exposure":["creative":true,"raw":false],"slider_approximation":["saturation_response":0.75,"vibrance_response":1.5],"live_light":["contrast":-0.15],"export_options":["long_edge":3840,"jpeg_quality":80],"output_selection":"jpeg_sdr"]
        var folder:[String:Any]=["sss_folder_defaults_version":1,"original_folder":originals.path,"pipeline_preset":recipe,"preset_sha256":"current","originals":["137.jpg":["source":"capture.DNG","source_bytes":3,"recipe_sha256":"current","auto_exposure":["creative_ev":0.58,"raw_ev":0]]]]
        let folderPath=FolderPhotoDefaults.url(for:result)
        try fm.createDirectory(at:folderPath.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONSerialization.data(withJSONObject:folder).write(to:folderPath)
        precondition(ExportedPhotoImport.Association(result).exists)
        let mapped=try ExportedPhotoImport(image:result)
        precondition(mapped.useOutputReference && mapped.resolve(known:[],associated:[])==source.standardizedFileURL)
        precondition(mapped.state.controls.exposure==0.58 && mapped.state.advanced.autoBright && mapped.state.advanced.demosaic==0)
        precondition(mapped.state.controls.saturation==0.12 && mapped.state.advanced.jpegQuality==80 && !mapped.state.advanced.outputIsHDR)
        precondition(!ExportedPhotoImport.Association(output.appendingPathComponent("unmapped.jpg")).exists)
        folder["originals"]=["137.jpg":["source":"../capture.DNG","auto_exposure":["creative_ev":0.58]]]
        try JSONSerialization.data(withJSONObject:folder).write(to:folderPath)
        precondition((try? ExportedPhotoImport(image:result))==nil)
        folder["originals"]=["137.jpg":["source":"capture.DNG"]]
        try JSONSerialization.data(withJSONObject:folder).write(to:folderPath)
        precondition((try? ExportedPhotoImport(image:result))==nil)
        // Immutable defaults work without a per-output map. Auto exposure
        // is recomputed by the caller, and RAW/JPEG siblings are disambiguated.
        let named=output.appendingPathComponent("capture.jpg");try Data([8]).write(to:named)
        let jpegCompanion=originals.appendingPathComponent("capture.JPG");try Data([9]).write(to:jpegCompanion)
        folder.removeValue(forKey:"originals")
        try JSONSerialization.data(withJSONObject:folder).write(to:folderPath)
        let simple=try ExportedPhotoImport(image:named,meter:{u,p in precondition(u.resolvingSymlinksInPath()==source.resolvingSymlinksInPath());return ["creative_ev":0.27,"raw_ev":0]})
        precondition(simple.resolve(known:[],associated:[])?.resolvingSymlinksInPath()==source.resolvingSymlinksInPath())
        precondition(simple.useOutputReference && simple.state.controls.exposure==0.27)
        let ambiguous=originals.appendingPathComponent("capture.CR3");try Data([10]).write(to:ambiguous)
        precondition((try? ExportedPhotoImport(image:named,meter:{_,_ in ["creative_ev":0.27]}))==nil)
        try fm.removeItem(at:ambiguous)
        print("Export sidecar naming, legacy and recorded RAW resolution, ambiguity, moved source and first-open saved edits verified")
    }
}
