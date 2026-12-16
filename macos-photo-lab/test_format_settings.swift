import Foundation
@main struct FormatSettingsTests {
    static func main() throws {
        var compression=AdvancedSettings()
        precondition(compression.avifQuantizer==38 && compression.jpegQuality==40)
        compression.avifQuantizer=38
        precondition(compression.avifQuality==40)
        for quantizer in 0...63 {
            compression.avifQuantizer=quantizer
            precondition(compression.avifQuantizer==quantizer && compression.jpegQuality==40)
        }
        precondition(compression.avifQuality==0)
        // All visible adjustment sliders have substantive help, and compact
        // RAW-development labels preserve the existing typed option values.
        let visibleSliders=["Exposure","Contrast","Highlights","Shadows","Saturation","Vibrance","Warmth offset","Tint offset",
                            "Highlight boost","Maximum headroom","RAW scene scale","Highlight threshold","Transition width",
                            "Target display peak","Gain map downsample","Gain map quality","Gain map gamma","RAW exposure",
                            "Preserve highlights","Maximum adjustment","Wavelet noise threshold","Median filter passes","Red CA scale","Blue CA scale",
                            "Hue saturation","Hue luminance","Hue rotation","Sharpen","Smoothing"]
        precondition(Set(visibleSliders)==Set(AdjustmentHelp.descriptions.keys))
        precondition(visibleSliders.allSatisfy{AdjustmentHelp.text($0).count>40})
        precondition(RAWDevelopmentChoices.whiteBalance.map(\.value)==["camera","auto","daylight"])
        precondition(RAWDevelopmentChoices.demosaic.map(\.value)==Array(-1...12))
        precondition(RAWDevelopmentChoices.recovery.map(\.value)==[0,1,2,5])
        precondition(RAWDevelopmentChoices.denoise.map(\.value)==[0,1,2])
        print("Technical adjustment help and compact RAW selector option values verified")
        // Draft movement changes only a private snapshot; final commit can
        // apply one property without overwriting unrelated edits.
        var committed=Controls(),advanced=AdvancedSettings.defaults
        var draft=SliderDraft(controls:committed,advanced:advanced,field:.controls(\.exposure),value:0.1)
        for i in 0..<100 {draft.update(Double(i)/100)}
        precondition(committed.exposure==0 && draft.controls.exposure==0.99)
        committed.contrast=0.2
        draft.field.apply(draft.value,controls:&committed,advanced:&advanced)
        precondition(committed.exposure==0.99 && committed.contrast==0.2)
        let sector=5
        var hue=SliderDraft(controls:committed,advanced:advanced,field:.advanced(\.hueSaturation[sector]),value:0.3)
        hue.update(0.7)
        precondition(advanced.hueSaturation[sector]==0 && hue.advanced.hueSaturation[sector]==0.7)
        precondition(hue.advanced.hueSaturation.enumerated().allSatisfy{$0.offset==sector || $0.element==0})
        hue.field.apply(hue.value,controls:&committed,advanced:&advanced)
        precondition(advanced.hueSaturation[sector]==0.7 && committed.exposure==0.99)
        print("Isolated slider drafts, exact final property commit and hue sector identity verified")
        var a=AdvancedSettings.defaults
        a.jpegQuality=70;a.longEdge=7680;a.headroom=5;a.jpegProgressive=true
        let avifStrength=a.switchFamily("AVIF",hdrStrength:1.3)
        precondition(a.outputSelection=="avif_pq" && a.avifQuality==40 && a.longEdge==3840 && avifStrength==1)
        a.outputFormat="avif_pq";a.avifQuality=20;a.avifSpeed=10;a.longEdge=1920;a.headroom=2
        let jpgStrength=a.switchFamily("JPEG",hdrStrength:0.8)
        precondition(a.outputSelection=="jpeg_hdr" && a.jpegQuality==70 && a.longEdge==7680 && a.headroom==5 && a.jpegProgressive==true && jpgStrength==1.3)
        a.syncFavorites(hdrStrength:jpgStrength)
        var restored=try JSONDecoder().decode(AdvancedSettings.self,from:JSONEncoder().encode(a))
        let strength=restored.switchFamily("AVIF",hdrStrength:jpgStrength)
        precondition(restored.outputSelection=="avif_pq" && restored.avifQuality==20 && restored.avifSpeed==10 && restored.longEdge==1920 && restored.headroom==2 && strength==0.8)

        let saved=String(decoding:try JSONEncoder().encode(restored),as:UTF8.self)
        let old=saved.replacingOccurrences(of:"avif_pq",with:"heic_adaptive")
            .replacingOccurrences(of:"avif",with:"heic").replacingOccurrences(of:"AVIF",with:"HEIC")
        var migrated=try JSONDecoder().decode(AdvancedSettings.self,from:Data(old.utf8))
        migrated.syncFavorites()
        precondition(migrated.outputSelection=="avif_pq" && migrated.avifQuality==20)
        precondition(migrated.formatFavorites?["HEIC"]==nil && migrated.formatFavorites?["JPEG"]?.jpegQuality==70)
        let savedAgain=String(decoding:try JSONEncoder().encode(migrated),as:UTF8.self)
        precondition(!savedAgain.lowercased().contains("heic"))
        var modes=AdvancedSettings.defaults
        _=modes.switchFamily("AVIF",hdrStrength:1)
        precondition(modes.avifFormatChoice == .pq)
        modes.avifFormatChoice = .sdr8
        precondition(modes.outputSelection=="avif_sdr" && modes.avifBitDepth==8 && !modes.outputIsHDR)
        modes.avifFormatChoice = .pq
        precondition(modes.outputSelection=="avif_pq" && modes.outputIsHDR && modes.avifBitDepth==8)
        modes.avifFormatChoice = .sdr10
        precondition(modes.outputSelection=="avif_sdr" && modes.avifBitDepth==10)
        modes.avifFormatChoice = .pq
        _=modes.switchFamily("JPEG",hdrStrength:1)
        _=modes.switchFamily("AVIF",hdrStrength:1)
        precondition(modes.avifFormatChoice == .pq && modes.avifBitDepth==10)

        // Legacy A/B slots can be in either order. Current live configuration wins.
        var legacy=AdvancedSettings()
        var jpg=AdvancedSettings();jpg.outputFormat="jpeg_sdr";jpg.jpegQuality=80
        var avif=AdvancedSettings();avif.outputFormat="avif_sdr";avif.avifQuality=30
        legacy.outputFavorites=[OutputFavorite(avif),OutputFavorite(jpg)]
        legacy.outputSlot=0;legacy.outputFormat="avif_sdr";legacy.avifQuality=50
        legacy.syncFavorites(hdrStrength:1)
        precondition(legacy.outputFavorites==nil && legacy.outputSlot==nil)
        _=legacy.switchFamily("JPEG",hdrStrength:1)
        precondition(legacy.outputSelection=="jpeg_sdr" && legacy.jpegQuality==80)
        _=legacy.switchFamily("AVIF",hdrStrength:1)
        precondition(legacy.outputSelection=="avif_sdr" && legacy.avifQuality==50)
        let neutral=AdvancedSettings.defaults
        var outputOnly=neutral;outputOnly.jpegQuality=70;outputOnly.headroom=3
        precondition(outputOnly.editMatches(neutral) && outputOnly.curvesMatch(neutral))
        var edited=neutral;edited.sharpen=0.3
        precondition(!edited.editMatches(neutral) && edited.curvesMatch(neutral))
        var curves=neutral;curves.defaultToneIn=[0,1];curves.defaultToneOut=[0,0.9]
        precondition(curves.editMatches(neutral) && !curves.curvesMatch(neutral))
        // The switch bypasses both curve strengths without discarding the
        // saved points, coefficients or unrelated creative/codec settings.
        curves.defaultCoefficients=Array(repeating:[0.1,0.0,0.0],count:13)
        curves.toneStrength=0.8;curves.colorStrength=0.7
        let enabledCurves=curves
        precondition(curves.areCurvesEnabled && curves.dictionary["tone_strength"] as? Double==0.8)
        curves.areCurvesEnabled=false
        precondition(!curves.curvesMatch(enabledCurves) && curves.editMatches(enabledCurves))
        precondition(curves.dictionary["tone_strength"] as? Double==0 && curves.dictionary["color_strength"] as? Double==0)
        precondition(curves.activeToneOut==enabledCurves.activeToneOut && curves.activeCoefficients==enabledCurves.activeCoefficients)
        precondition(curves.renderIdentity != enabledCurves.renderIdentity)
        var copied=try JSONDecoder().decode(AdvancedSettings.self,from:JSONEncoder().encode(curves))
        precondition(!copied.areCurvesEnabled)
        copied.areCurvesEnabled=true
        precondition(copied==enabledCurves && copied.dictionary["color_strength"] as? Double==0.7)
        var independent=AdvancedSettings.defaults;independent.defaultToneOut=[0,0.5];independent.sharpen=0.3
        independent.applyChanges(from:enabledCurves,to:curves,hdrStrength:1)
        precondition(!independent.areCurvesEnabled && independent.defaultToneOut==[0,0.5] && independent.sharpen==0.3)
        independent.applyChanges(from:curves,to:enabledCurves,hdrStrength:1)
        precondition(independent.areCurvesEnabled && independent.defaultToneOut==[0,0.5])
        let legacyCurves=try JSONDecoder().decode(AdvancedSettings.self,from:JSONEncoder().encode(AdvancedSettings.defaults))
        precondition(legacyCurves.areCurvesEnabled)
        curves=enabledCurves;curves.toneStrength=1;curves.colorStrength=1
        print("Curve bypass, independent multi-photo toggle, and lossless persistence verified")
        var bypass=AdvancedSettings.defaults
        bypass.rawEV=0.7;bypass.wb="daylight";bypass.hueSaturation[2]=0.4;bypass.sharpen=0.8
        let allOn=bypass
        precondition(AdjustmentSection.allCases.allSatisfy{bypass.sectionApplied($0)})
        bypass.setSectionEnabled(.raw,false)
        precondition(!bypass.sectionApplied(.raw) && bypass.sectionApplied(.hue))
        precondition((bypass.dictionary["raw_options"] as? NSDictionary)==(AdvancedSettings.defaults.dictionary["raw_options"] as? NSDictionary))
        precondition(bypass.rawEV==0.7 && bypass.wb=="daylight")
        bypass.setSectionEnabled(.hue,false)
        let previous=bypass
        bypass.areAdjustmentsEnabled=false
        precondition(AdjustmentSection.allCases.allSatisfy{!bypass.sectionApplied($0)})
        precondition(bypass.sectionEnabled(.detail) && !bypass.sectionEnabled(.raw))
        precondition((bypass.dictionary["detail_options"] as? NSDictionary)==(AdvancedSettings.defaults.dictionary["detail_options"] as? NSDictionary))
        precondition(bypass.sharpen==0.8 && bypass.hueSaturation[2]==0.4)
        precondition(!bypass.editMatches(previous) && bypass.curvesMatch(previous) && bypass.renderIdentity != previous.renderIdentity)
        var persisted=try JSONDecoder().decode(AdvancedSettings.self,from:JSONEncoder().encode(bypass))
        precondition(persisted==bypass)
        persisted.areAdjustmentsEnabled=true
        precondition(persisted==previous)
        var selected=allOn;selected.setSectionEnabled(.color,false);selected.sharpen=0.5
        selected.applyChanges(from:previous,to:bypass,hdrStrength:1)
        precondition(!selected.areAdjustmentsEnabled && !selected.sectionEnabled(.color) && selected.sectionEnabled(.raw) && selected.sharpen==0.5)
        var detailOff=allOn;detailOff.setSectionEnabled(.detail,false)
        selected.applyChanges(from:allOn,to:detailOff,hdrStrength:1)
        precondition(!selected.sectionEnabled(.detail) && !selected.sectionEnabled(.color) && selected.sharpen==0.5)
        print("Independent Edit switches, retained master state, default RAW fallback and lossless persistence verified")
        var light=Controls();light.hdr=1.5;precondition(light.editMatches(Controls()))
        light.exposure=0.1;precondition(!light.editMatches(Controls()))
        let base=AdvancedSettings.defaults
        precondition(!base.hasEditAdjustments(Controls()))
        var changedLight=Controls();changedLight.exposure=0.1
        precondition(base.hasEditAdjustments(changedLight))
        precondition(base.hasEditAdjustments(.learned))
        var changedAdvanced=base;changedAdvanced.rawEV=0.5
        precondition(changedAdvanced.hasEditAdjustments(Controls()))
        precondition(!outputOnly.hasEditAdjustments(Controls()))
        precondition(!curves.hasEditAdjustments(Controls()))
        var onlyHDR=Controls();onlyHDR.hdr=1.7
        precondition(!base.hasEditAdjustments(onlyHDR))
        let path=URL(fileURLWithPath:"/tmp/My preset")
        let folder=SettingsFolderNaming.withExtension(path)
        precondition(folder.lastPathComponent=="My preset.photolab")
        precondition(SettingsFolderNaming.withExtension(folder)==folder)
        precondition(SettingsFolderNaming.displayName(folder)=="My preset")
        precondition(SettingsFolderNaming.displayName(path)=="My preset")
        var targetControls=Controls();targetControls.exposure = -0.5;targetControls.saturation=0.3
        var activeControls=Controls();activeControls.exposure=0.8
        targetControls.applyChanges(from:Controls(),to:activeControls)
        precondition(targetControls.exposure==0.8 && targetControls.saturation==0.3)
        var before=AdvancedSettings.defaults
        var after=before;after.sharpen=0.8;after.hueSaturation[2]=0.4;after.jpegQuality=90
        var destination=before;destination.smooth=0.5;destination.hueSaturation[4]=0.9
        destination.applyChanges(from:before,to:after,hdrStrength:1)
        precondition(destination.sharpen==0.8 && destination.smooth==0.5 && destination.hueSaturation[2]==0.4 && destination.hueSaturation[4]==0.9 && destination.jpegQuality==90)
        before=after;_=after.switchFamily("AVIF",hdrStrength:1);after.avifQuality=70
        destination.applyChanges(from:before,to:after,hdrStrength:1)
        precondition(destination.outputFamily=="AVIF" && destination.avifQuality==70 && destination.smooth==0.5)
        var cropSettings=AdvancedSettings.defaults
        var crop=CropSettings();crop.setRect(CGRect(x:0.1,y:0.2,width:0.7,height:0.6));crop.angle=8
        cropSettings.crop=crop
        let cropRoundTrip=try JSONDecoder().decode(AdvancedSettings.self,from:JSONEncoder().encode(cropSettings))
        precondition(cropRoundTrip.cropSelection==crop && cropRoundTrip.hasEditAdjustments(Controls()))
        precondition(cropSettings.dictionary["crop"] != nil && AdvancedSettings.defaults.dictionary["crop"]==nil)
        _=cropSettings.switchFamily("AVIF",hdrStrength:1)
        precondition(cropSettings.cropSelection==crop,"Changing format must preserve image geometry")
        var target=AdvancedSettings.defaults
        target.applyChanges(from:.defaults,to:cropSettings,hdrStrength:1)
        precondition(target.cropSelection==crop)
        print("Per-format settings, legacy migration, panel change classification and persisted round trip verified")
    }
}
