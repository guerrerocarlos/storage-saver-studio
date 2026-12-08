import Foundation
@main struct FormatSettingsTests {
    static func main() throws {
        var a=AdvancedSettings.defaults
        a.jpegQuality=70;a.longEdge=7680;a.headroom=5;a.jpegProgressive=true
        let heicStrength=a.switchFamily("HEIC",hdrStrength:1.3)
        precondition(a.outputSelection=="heic_adaptive" && a.heicQuality==40 && a.longEdge==3840 && heicStrength==1)
        a.outputFormat="heic_pq";a.heicQuality=20;a.heicPreset="ultrafast";a.longEdge=1920;a.headroom=2
        let jpgStrength=a.switchFamily("JPEG",hdrStrength:0.8)
        precondition(a.outputSelection=="jpeg_hdr" && a.jpegQuality==70 && a.longEdge==7680 && a.headroom==5 && a.jpegProgressive==true && jpgStrength==1.3)
        a.syncFavorites(hdrStrength:jpgStrength)
        var restored=try JSONDecoder().decode(AdvancedSettings.self,from:JSONEncoder().encode(a))
        let strength=restored.switchFamily("HEIC",hdrStrength:jpgStrength)
        precondition(restored.outputSelection=="heic_pq" && restored.heicQuality==20 && restored.heicPreset=="ultrafast" && restored.longEdge==1920 && restored.headroom==2 && strength==0.8)

        // Legacy A/B slots can be in either order. Current live configuration wins.
        var legacy=AdvancedSettings()
        var jpg=AdvancedSettings();jpg.outputFormat="jpeg_sdr";jpg.jpegQuality=80
        var heic=AdvancedSettings();heic.outputFormat="heic_sdr";heic.heicQuality=30
        legacy.outputFavorites=[OutputFavorite(heic),OutputFavorite(jpg)]
        legacy.outputSlot=0;legacy.outputFormat="heic_sdr";legacy.heicQuality=50
        legacy.syncFavorites(hdrStrength:1)
        precondition(legacy.outputFavorites==nil && legacy.outputSlot==nil)
        _=legacy.switchFamily("JPEG",hdrStrength:1)
        precondition(legacy.outputSelection=="jpeg_sdr" && legacy.jpegQuality==80)
        _=legacy.switchFamily("HEIC",hdrStrength:1)
        precondition(legacy.outputSelection=="heic_sdr" && legacy.heicQuality==50)
        let neutral=AdvancedSettings.defaults
        var outputOnly=neutral;outputOnly.jpegQuality=70;outputOnly.headroom=3
        precondition(outputOnly.editMatches(neutral) && outputOnly.curvesMatch(neutral))
        var edited=neutral;edited.sharpen=0.3
        precondition(!edited.editMatches(neutral) && edited.curvesMatch(neutral))
        var curves=neutral;curves.defaultToneIn=[0,1];curves.defaultToneOut=[0,0.9]
        precondition(curves.editMatches(neutral) && !curves.curvesMatch(neutral))
        var light=Controls();light.hdr=1.5;precondition(light.editMatches(Controls()))
        light.exposure=0.1;precondition(!light.editMatches(Controls()))
        print("Per-format settings, legacy migration, panel change classification and persisted round trip verified")
    }
}
