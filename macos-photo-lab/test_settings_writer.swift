import Foundation

@main struct WriterTests {
    static func main() throws {
        let name="SSPhotoLab-Test-"+UUID().uuidString
        let defaults=UserDefaults(suiteName:name)!
        defer{defaults.removePersistentDomain(forName:name)}
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer {try? FileManager.default.removeItem(at:directory)}
        let manifestURL=directory.appendingPathComponent("Filmstrip.json")
        let writer=SettingsWriter(defaults:defaults,filmstripURL:manifestURL)
        for i in 0...100 {
            var c=Controls();c.exposure=Double(i)/100
            var a=AdvancedSettings.defaults;a.jpegQuality=Double(i)
            writer.submit(.init(controls:c,advanced:a,editTouched:i>0,curvesTouched:false))
        }
        writer.flush()
        let c=try JSONDecoder().decode(Controls.self,from:defaults.data(forKey:"controls")!)
        let a=try JSONDecoder().decode(AdvancedSettings.self,from:defaults.data(forKey:"advanced")!)
        precondition(c.exposure==1 && a.jpegQuality==100 && defaults.bool(forKey:"editTouched"))
        precondition(a.formatFavorites?["JPEG"]?.jpegQuality==100)
        var unsavedControls=Controls();unsavedControls.exposure=0.45
        var unsavedAdvanced=AdvancedSettings.defaults
        unsavedAdvanced.jpegQuality=80
        let unsaved=UnsavedSettings(controls:unsavedControls,advanced:unsavedAdvanced,editTouched:true,curvesTouched:false)
        precondition(unsaved.matches(controls:unsavedControls,advanced:unsavedAdvanced))
        precondition(!unsaved.matches(controls:Controls(),advanced:.defaults))
        // Loading a clean preset must not discard the preserved unsaved edits.
        writer.submit(.init(controls:Controls(),advanced:.defaults,editTouched:false,curvesTouched:false,lastUnsaved:unsaved))
        writer.flush()
        let restored=try JSONDecoder().decode(UnsavedSettings.self,from:defaults.data(forKey:"lastUnsavedSettings")!)
        precondition(restored==unsaved && restored.advanced.formatFavorites?["JPEG"]?.jpegQuality==80)
        let editor=try JSONSerialization.jsonObject(with:JSONEncoder().encode(unsaved))
        let portable=try JSONSerialization.data(withJSONObject:["photo_settings_version":1,"editor_settings":editor,"pipeline_preset":["output_selection":"jpeg_sdr"]])
        let shared=try JSONDecoder().decode(SharedPhotoSettings.self,from:portable)
        precondition(shared.editor_settings==unsaved)
        let compact=try CompactPhotoSettings.encode(unsaved)
        let compactDecoded=try CompactPhotoSettings.decode(compact)
        precondition(compactDecoded==unsaved)
        let compactJSON=try JSONSerialization.jsonObject(with:compact) as! [String:Any]
        precondition(compactJSON["pipeline_preset"]==nil && compactJSON["editTouched"]==nil)
        precondition((compactJSON["advanced"] as? [String:Any])?.keys.sorted()==["jpegQuality"])
        var changed=unsaved
        changed.advanced.outputFormat="jpeg_sdr"
        changed.advanced.rawEV=0.44280133928571441
        changed.controls.exposure=0.3845159774436091
        changed.controls.vibrance=0.52080151550751885
        changed.advanced.syncFavorites(hdrStrength:changed.controls.hdr)
        let compactChanged=try CompactPhotoSettings.encode(changed)
        let changedDecoded=try CompactPhotoSettings.decode(compactChanged)
        precondition(changedDecoded==changed)
        let changedJSON=try JSONSerialization.jsonObject(with:compactChanged) as! [String:Any]
        let advancedDiff=changedJSON["advanced"] as! [String:Any]
        precondition(Set(advancedDiff.keys)==Set(["jpegQuality","outputFormat","rawEV"]))
        var complex=changed
        complex.advanced.defaultToneIn=[0,0.3,1];complex.advanced.defaultToneOut=[0,0.4,1]
        complex.advanced.hueSaturation[3]=0.2
        complex.advanced.formatFavorites?["HEIC"]?.heicQuality=90
        complex.advanced.formatFavorites?["HEIC"]?.hdrStrength=0.7
        complex.curvesTouched=true
        let complexEncoded=try CompactPhotoSettings.encode(complex)
        let complexDecoded=try CompactPhotoSettings.decode(complexEncoded)
        precondition(complexDecoded==complex)
        var heic=complex
        _=heic.advanced.switchFamily("HEIC",hdrStrength:heic.controls.hdr)
        heic.advanced.heicBitDepth=8
        heic.advanced.outputFormat="heic_sdr"
        heic.advanced.syncFavorites(hdrStrength:heic.controls.hdr)
        let heicDecoded=try CompactPhotoSettings.decode(CompactPhotoSettings.encode(heic))
        precondition(heicDecoded==heic,"Active HEIC and changed inactive JPEG must round trip")
        let neutral=UnsavedSettings(controls:Controls(),advanced:.defaults,editTouched:false,curvesTouched:false)
        let neutralEncoded=try CompactPhotoSettings.encode(neutral)
        let neutralDecoded=try CompactPhotoSettings.decode(neutralEncoded)
        precondition(neutralDecoded==neutral)
        let neutralJSON=try JSONSerialization.jsonObject(with:neutralEncoded) as! [String:Any]
        precondition(neutralJSON.count==1)
        print("Compact clipboard defaults, inactive codec, curves and exact round trips verified")
        let sidecar=try JSONSerialization.data(withJSONObject:["photo_lab_sidecar_version":1,"editor_settings":editor])
        let decoded=try JSONDecoder().decode(PhotoLabSidecar.self,from:sidecar)
        precondition(decoded.photoLabSidecarVersion==1 && decoded.editorSettings==unsaved)
        writer.submit(.init(controls:unsavedControls,advanced:unsavedAdvanced,editTouched:false,curvesTouched:false,lastUnsaved:nil))
        writer.flush()
        precondition(defaults.data(forKey:"lastUnsavedSettings")==nil)
        let first=UUID(),second=UUID()
        let state=PhotoEditState(controls:unsavedControls,advanced:unsavedAdvanced,profile:nil,editTouched:true,curvesTouched:false)
        let manifest=PersistedFilmstrip(entries:[
            .init(id:first,source:URL(fileURLWithPath:"/tmp/one.CR3"),state:state,opened:true,exportedURL:URL(fileURLWithPath:"/tmp/one.jpg"),rendered:true),
            .init(id:second,source:URL(fileURLWithPath:"/Volumes/Offline/two.CR3"),state:state,opened:false,exportedURL:nil,rendered:false)
        ],selectedID:first)
        writer.submit(.init(controls:unsavedControls,advanced:unsavedAdvanced,editTouched:true,curvesTouched:false,filmstrip:manifest))
        writer.flush()
        let reopened=SettingsWriter(defaults:defaults,filmstripURL:manifestURL)
        let loaded=try reopened.loadFilmstrip()
        precondition(loaded==manifest && loaded?.entries.count==2 && loaded?.selectedID==first)
        precondition(loaded?.entries.allSatisfy{$0.disposition==nil}==true, "Legacy manifest without marks must decode")
        // Unavailable paths are preserved rather than silently discarded.
        precondition(loaded?.entries[1].source.path=="/Volumes/Offline/two.CR3")
        var newestState=state;newestState.controls.exposure=1
        var rejected=manifest.entries[1];rejected.disposition = .rejected
        let updated=PersistedFilmstrip(entries:[
            .init(id:first,source:manifest.entries[0].source,state:newestState,opened:true,exportedURL:manifest.entries[0].exportedURL,rendered:true,disposition:.picked),
            rejected
        ],selectedID:second)
        writer.submit(.init(controls:Controls(),advanced:.defaults,editTouched:false,curvesTouched:false,filmstrip:updated))
        writer.flush()
        let latest=try reopened.loadFilmstrip()
        precondition(latest==updated && latest?.entries[0].state.controls.exposure==1)
        precondition(latest?.entries.map(\.disposition)==[.picked,.rejected])
        let copy=VirtualPhotoCopy(createdAt:Date(timeIntervalSince1970:1_765_000_000.123))
        let variantRecord=PersistedFilmstrip.Record(id:UUID(),source:manifest.entries[0].source,state:state,opened:true,exportedURL:nil,rendered:false,virtualCopy:copy,reference:PhotoReference(source:URL(fileURLWithPath:"/tmp/reference.jpg"),visible:false))
        let withCopy=PersistedFilmstrip(entries:updated.entries+[variantRecord],selectedID:variantRecord.id)
        writer.submit(.init(controls:Controls(),advanced:.defaults,editTouched:false,curvesTouched:false,filmstrip:withCopy))
        writer.flush()
        let loadedCopy=try reopened.loadFilmstrip()
        precondition(loadedCopy==withCopy && loadedCopy?.entries.last?.virtualCopy?.suffix==copy.suffix)
        precondition(loadedCopy?.entries.last?.reference?.visible==false && loadedCopy?.entries.first?.reference==nil)
        print("Coalesced settings, Last unsaved, full filmstrip and individual edits round trip verified")
    }
}
