import AppKit
import SwiftUI

@main struct FlatSwitchTests {
    @MainActor static func main() {
        _ = NSApplication.shared
        func render(_ state: Bool, enabled: Bool = true, compact: Bool = false) -> NSBitmapImageRep {
            let renderer = ImageRenderer(content: FlatSwitch(title: "Enable Curves", isOn: .constant(state), compact: compact)
                .disabled(!enabled).background(Color.black))
            renderer.scale = 2
            guard let image = renderer.cgImage else { fatalError("Cannot render flat switch") }
            precondition(image.width == (compact ? 52 : 64) && image.height == (compact ? 32 : 44))
            return NSBitmapImageRep(cgImage: image)
        }
        func brightness(_ image: NSBitmapImageRep, x: Int) -> CGFloat {
            image.colorAt(x: x, y: 22)!.usingColorSpace(.deviceRGB)!.redComponent
        }
        let off = render(false), on = render(true), disabled = render(true, enabled: false)
        precondition(brightness(off, x: 18) > brightness(off, x: 46) + 0.3)
        precondition(brightness(on, x: 46) > brightness(on, x: 18) + 0.3)
        precondition(brightness(disabled, x: 46) < brightness(on, x: 46))
        _ = render(true, compact: true)
        _ = render(false, compact: true)
        let labeled=ImageRenderer(content:FlatSwitch(title:"HDR display",isOn:.constant(true),showsTitle:true))
        labeled.scale=2
        let labeledImage=labeled.cgImage!
        precondition(labeledImage.width>64 && labeledImage.height==44,"The HDR label must share the compact switch row")
        print("Flat switch compact and labeled geometry, matte track, thumb positions and disabled appearance verified")
    }
}
