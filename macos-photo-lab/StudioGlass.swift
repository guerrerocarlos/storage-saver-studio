import SwiftUI

/// One glass surface per panel; no nested blur layers under the controls.
/// macOS 15 retains the translucent material fallback.
extension View {
    @ViewBuilder func studioGlassSurface(darkness:Double,cornerRadius:CGFloat=10)->some View {
        let shape=RoundedRectangle(cornerRadius:cornerRadius)
        if #available(macOS 26.0,*) {
            self.glassEffect(.regular.tint(Color.black.opacity(darkness)),in:shape)
        } else {
            self.background {
                shape.fill(.ultraThinMaterial)
                    .overlay{shape.fill(Color.black.opacity(darkness))}
            }
        }
    }
}
