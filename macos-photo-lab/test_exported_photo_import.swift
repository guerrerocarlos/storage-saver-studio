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
        let ordinary=dir.appendingPathComponent("ordinary.JPG")
        precondition(ExportedPhotoImport.isJPEGSource(ordinary) && ExportedPhotoImport.matchingSidecar(for:ordinary)==nil)
        let image=dir.appendingPathComponent("photo-20261208-123456.HEIC")
        let sidecar=ExportedPhotoImport.sidecarURL(for:image)
        precondition(sidecar.deletingLastPathComponent().lastPathComponent==".photolab")
        try fm.createDirectory(at:sidecar.deletingLastPathComponent(),withIntermediateDirectories:false)
        precondition(sidecar.lastPathComponent=="photo-20261208-123456.HEIC.photolab.json")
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
        let hiddenLegacy=sidecar.deletingLastPathComponent().appendingPathComponent(adjacent.lastPathComponent)
        json["source_path"]=raw.path;try write(to:hiddenLegacy)
        let hidden=try ExportedPhotoImport(image:image)
        precondition(hidden.resolve(known:[],associated:[])==raw.standardizedFileURL)
        try write(to:sidecar)
        let jpeg=image.deletingPathExtension().appendingPathExtension("jpg")
        var jpegControls=controls;jpegControls.exposure = -0.7
        let jpegSettings=UnsavedSettings(controls:jpegControls,advanced:.defaults,editTouched:true,curvesTouched:false)
        json["editor_settings"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(jpegSettings))
        let jpegSidecar=ExportedPhotoImport.sidecarURL(for:jpeg)
        precondition(jpegSidecar.lastPathComponent=="photo-20261208-123456.jpg.photolab.json")
        try write(to:jpegSidecar)
        let jpegImport=try ExportedPhotoImport(image:jpeg)
        precondition(jpegImport.state.controls.exposure == -0.7)
        let modern=try ExportedPhotoImport(image:image)
        precondition(modern.resolve(known:[],associated:[])==raw.standardizedFileURL)
        precondition(modern.state.controls.exposure==0.5)
        try fm.removeItem(at:raw)
        precondition(modern.resolve(known:[other],associated:[])==other.standardizedFileURL)
        var filmstrip=FilmstripSession<PhotoEditState>()
        var initial=legacy.state;initial.controls.exposure=0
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
        json["output_file"]="unrelated.heic";try write(to:unrelatedLegacy)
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
        print("Export sidecar naming, legacy and recorded RAW resolution, ambiguity, moved source and first-open saved edits verified")
    }
}
