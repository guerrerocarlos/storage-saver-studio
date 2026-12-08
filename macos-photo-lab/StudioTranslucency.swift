import SwiftUI

/// A simple translucent tint that lets the aligned photo backdrop show through
/// without blur, refraction, or compositor-dependent glass effects.
extension View {
    func studioTranslucentSurface(darkness:Double,cornerRadius:CGFloat=10)->some View {
        self.background {
            RoundedRectangle(cornerRadius:cornerRadius)
                .fill(Color.black.opacity(darkness))
        }
    }
}
