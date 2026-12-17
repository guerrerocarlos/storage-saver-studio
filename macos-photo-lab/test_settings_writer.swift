import Foundation
import AppKit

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
        complex.advanced.formatFavorites?["AVIF"]?.avifQuality=90
        complex.advanced.formatFavorites?["AVIF"]?.hdrStrength=0.7
        complex.curvesTouched=true
        let complexEncoded=try CompactPhotoSettings.encode(complex)
        let complexDecoded=try CompactPhotoSettings.decode(complexEncoded)
        precondition(complexDecoded==complex)
        var avif=complex
        _=avif.advanced.switchFamily("AVIF",hdrStrength:avif.controls.hdr)
        avif.advanced.avifBitDepth=8
        avif.advanced.outputFormat="avif_sdr"
        avif.advanced.syncFavorites(hdrStrength:avif.controls.hdr)
        let avifDecoded=try CompactPhotoSettings.decode(CompactPhotoSettings.encode(avif))
        precondition(avifDecoded==avif,"Active AVIF and changed inactive JPEG must round trip")
        let neutral=UnsavedSettings(controls:Controls(),advanced:.defaults,editTouched:false,curvesTouched:false)
        let neutralEncoded=try CompactPhotoSettings.encode(neutral)
        let neutralDecoded=try CompactPhotoSettings.decode(neutralEncoded)
        precondition(neutralDecoded==neutral)
        let neutralJSON=try JSONSerialization.jsonObject(with:neutralEncoded) as! [String:Any]
        precondition(neutralJSON.count==1)
        var disabledEdits=complex
        disabledEdits.advanced.areAdjustmentsEnabled=false
        disabledEdits.advanced.setSectionEnabled(.hue,false)
        disabledEdits.editTouched=true
        let disabledRoundTrip=try CompactPhotoSettings.decode(CompactPhotoSettings.encode(disabledEdits))
        precondition(disabledRoundTrip==disabledEdits)
        precondition(disabledRoundTrip.advanced.hueSaturation[3]==0.2 && !disabledRoundTrip.advanced.sectionEnabled(.hue))
        // Sparse merge keeps every omitted value on the destination, including
        // explicit zero when someone enters it in a hand-written patch.
        var destination=complex
        destination.controls.exposure=1.2;destination.controls.shadows=0.83
        destination.advanced.jpegQuality=90
        destination.advanced.outputFormat="jpeg_sdr"
        destination.advanced.syncFavorites(hdrStrength:destination.controls.hdr)
        let sparse=Data(#"{"photo_settings_version":2,"controls":{"exposure":0,"vibrance":0.4},"advanced":{"rawEV":0.25}}"#.utf8)
        let merged=try CompactPhotoSettings.decode(sparse,onto:destination)
        precondition(merged.controls.exposure==0 && merged.controls.vibrance==0.4 && merged.controls.shadows==0.83)
        precondition(merged.advanced.rawEV==0.25 && merged.advanced.jpegQuality==90 && merged.advanced.outputSelection=="jpeg_sdr")
        precondition(merged.advanced.defaultToneOut==destination.advanced.defaultToneOut && merged.advanced.formatFavorites?["AVIF"]==destination.advanced.formatFavorites?["AVIF"])
        let replaced=try CompactPhotoSettings.decode(sparse)
        precondition(replaced.controls.shadows==0 && replaced.advanced.jpegQuality==40 && replaced.advanced.outputSelection=="jpeg_hdr")
        var calibration=AutoExposureCalibration();calibration.target=0.0625
        let portableCalibration=try CompactPhotoSettings.encode(changed,calibration:calibration)
        let calJSON=try JSONSerialization.jsonObject(with:portableCalibration) as! [String:Any]
        precondition((calJSON["auto_exposure"] as? [String:Any])?.keys.sorted()==["target"])
        let decodedCal=try CompactPhotoSettings.calibration(portableCalibration)
        precondition(decodedCal==calibration)
        let fullTarget=AutoExposureCalibration(target:0.1,highlightCeiling:0.98)
        let mergedCal=try CompactPhotoSettings.calibration(portableCalibration,onto:fullTarget)
        precondition(mergedCal.target==0.0625 && mergedCal.highlightCeiling==0.98)
        let invalidCal=Data(#"{"photo_settings_version":2,"auto_exposure":{"target":1}}"#.utf8)
        precondition((try? CompactPhotoSettings.calibration(invalidCal))==nil)
        // Reset only adjustments, preserving ALL output/HDR choices per photo.
        for format in ["jpeg_sdr","jpeg_hdr","avif_sdr","avif_pq"] {
            var edits=destination.advanced
            edits.outputFormat=format;edits.headroom=7.5;edits.mapQuality=64
            edits.minContentBoost=1.1;edits.maxContentBoost=3
            var controls=destination.controls;controls.hdr=0.4
            edits.syncFavorites(hdrStrength:controls.hdr)
            let inactiveFamily=edits.outputFamily=="JPEG" ? "AVIF":"JPEG"
            edits.formatFavorites?[inactiveFamily]?.mapGamma=1.5
            let current=PhotoEditState(controls:controls,advanced:edits,profile:nil,editTouched:true,curvesTouched:true)
            let reset=current.resettingAdjustments(profile:nil)
            precondition(reset.controls.editMatches(Controls()) && reset.controls.hdr==0.4)
            precondition(reset.advanced.editMatches(.defaults) && reset.advanced.curvesMatch(.defaults))
            precondition(reset.advanced.outputSelection==format && reset.advanced.formatFavorites==edits.formatFavorites)
            precondition(OutputFavorite(reset.advanced,hdrStrength:reset.controls.hdr)==OutputFavorite(edits,hdrStrength:controls.hdr))
        }
        // HDR reset is the inverse: preserve creative/RAW/curve/crop state,
        // active output variant and primary compression settings, and the
        // inactive family's independent favorite.
        for format in ["jpeg_sdr","jpeg_hdr","avif_sdr","avif_pq"] {
            var a=destination.advanced
            a.outputFormat=format;a.headroom=6;a.sceneScale=5;a.threshold=1.1;a.transition=0.8
            a.mapScale=8;a.mapQuality=60;a.mapGamma=2;a.multiChannel=true;a.encoderPreset=0
            a.displayNits=1200;a.minContentBoost=1.1;a.maxContentBoost=8
            a.jpegQuality=72;a.avifQuality=65;a.longEdge=1920
            var crop=CropSettings();crop.angle=12;a.crop=crop
            var c=destination.controls;c.hdr=0.5
            a.syncFavorites(hdrStrength:c.hdr)
            let inactive=a.outputFamily=="JPEG" ? "AVIF":"JPEG"
            a.formatFavorites?[inactive]?.mapGamma=1.7
            let state=PhotoEditState(controls:c,advanced:a,profile:UUID(),editTouched:true,curvesTouched:true)
            var rotated=state
            crop.x=0.1;crop.y=0.2;crop.width=0.6;crop.height=0.5;crop.quarterTurns=3
            rotated.advanced.crop=crop
            let uncropped=rotated.resettingCrop()
            precondition(uncropped.advanced.cropSelection.isIdentity && uncropped.advanced.crop==nil)
            rotated.advanced.crop=nil
            precondition(uncropped==rotated && uncropped.resettingCrop()==uncropped)
            let reset=state.resettingHDR(), d=AdvancedSettings.defaults
            precondition(reset.controls.editMatches(c) && reset.controls.hdr==1)
            precondition(reset.advanced.editMatches(a) && reset.advanced.curvesMatch(a))
            precondition(reset.profile==state.profile && reset.editTouched && reset.curvesTouched)
            precondition(reset.advanced.outputSelection==format && reset.advanced.longEdge==1920 && reset.advanced.avifQuality==65)
            precondition(reset.advanced.jpegQuality==72)
            precondition(reset.advanced.headroom==d.headroom && reset.advanced.sceneScale==d.sceneScale && reset.advanced.threshold==d.threshold && reset.advanced.transition==d.transition)
            precondition(reset.advanced.mapScale==d.mapScale && reset.advanced.mapQuality==d.mapQuality && reset.advanced.mapGamma==d.mapGamma && reset.advanced.multiChannel==d.multiChannel && reset.advanced.encoderPreset==d.encoderPreset && reset.advanced.displayNits==d.displayNits)
            precondition(reset.advanced.minContentBoost==nil && reset.advanced.maxContentBoost==nil)
            precondition(reset.advanced.formatFavorites?[inactive]==a.formatFavorites?[inactive])
            precondition(reset.advanced.formatFavorites?[a.outputFamily]==OutputFavorite(reset.advanced,hdrStrength:1))
            precondition(reset.resettingHDR()==reset)
        }
        // Real AppKit pasteboard (named, not the owner's general clipboard).
        let board=NSPasteboard.withUniqueName()
        defer{board.releaseGlobally()}
        precondition(PhotoSettingsClipboard.write(complex,calibration:calibration,to:board))
        precondition(board.types?.contains(PhotoSettingsClipboard.nativeType)==true && board.types?.contains(.string)==true)
        precondition(PhotoSettingsClipboard.read(from:board)==complex)
        let publicText=board.string(forType:.string)!
        let publicData=Data(publicText.utf8)
        let publicSettings=try CompactPhotoSettings.decode(publicData)
        precondition(publicSettings==complex)
        let publicCalibration=try CompactPhotoSettings.calibration(publicData)
        precondition(publicCalibration==calibration)
        board.clearContents();board.setString(publicText,forType:.string)
        precondition(PhotoSettingsClipboard.read(from:board)==complex,"Text-only paste must work")
        print("Native and text clipboard types, compact defaults, sparse merges, calibration, independent HDR and adjustment resets, and exact round trips verified")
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
        let variantRecord=PersistedFilmstrip.Record(id:UUID(),source:manifest.entries[0].source,state:state,opened:true,exportedURL:nil,rendered:false,virtualCopy:copy,reference:PhotoReference(source:URL(fileURLWithPath:"/tmp/reference.jpg"),visible:true),referencePaneEnabled:true)
        let withCopy=PersistedFilmstrip(entries:updated.entries+[variantRecord],selectedID:variantRecord.id)
        writer.submit(.init(controls:Controls(),advanced:.defaults,editTouched:false,curvesTouched:false,filmstrip:withCopy))
        writer.flush()
        let loadedCopy=try reopened.loadFilmstrip()
        precondition(loadedCopy==withCopy && loadedCopy?.entries.last?.virtualCopy?.suffix==copy.suffix)
        precondition(loadedCopy?.entries.last?.reference?.visible==true && loadedCopy?.entries.last?.referencePaneEnabled==true && loadedCopy?.entries.first?.reference==nil && loadedCopy?.entries.first?.referencePaneEnabled==nil)
        print("Coalesced settings, Last unsaved, full filmstrip and individual edits round trip verified")
    }
}
