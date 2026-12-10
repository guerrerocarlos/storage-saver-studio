import AppKit
import SwiftUI

@main struct FlatSwitchTests {
    @MainActor static func main() {
        _ = NSApplication.shared
        func render(_ state: Bool, enabled: Bool = true) -> NSBitmapImageRep {
            let renderer = ImageRenderer(content: FlatSwitch(title: "Enable Curves", isOn: .constant(state))
                .disabled(!enabled).background(Color.black))
            renderer.scale = 2
            guard let image = renderer.cgImage else { fatalError("Cannot render flat switch") }
            precondition(image.width == 64 && image.height == 44)
            return NSBitmapImageRep(cgImage: image)
        }
        func brightness(_ image: NSBitmapImageRep, x: Int) -> CGFloat {
            image.colorAt(x: x, y: 22)!.usingColorSpace(.deviceRGB)!.redComponent
        }
        let off = render(false), on = render(true), disabled = render(true, enabled: false)
        precondition(brightness(off, x: 18) > brightness(off, x: 46) + 0.3)
        precondition(brightness(on, x: 46) > brightness(on, x: 18) + 0.3)
        precondition(brightness(disabled, x: 46) < brightness(on, x: 46))
        print("Flat switch compact geometry, matte track, thumb positions and disabled appearance verified")
    }
}
