import Foundation

@main struct WriterTests {
    static func main() throws {
        let name="SSPhotoLab-Test-"+UUID().uuidString
        let defaults=UserDefaults(suiteName:name)!
        defer{defaults.removePersistentDomain(forName:name)}
        let writer=SettingsWriter(defaults:defaults)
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
        print("Coalesced settings persistence retained the newest snapshot")
    }
}
