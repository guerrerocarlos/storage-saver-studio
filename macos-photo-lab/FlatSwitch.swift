import SwiftUI

/// A compact, matte switch with a stationary track and an immediate thumb
/// position change. No system switch material or transition is used to draw it.
struct FlatSwitch: View {
    let title: String
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled
    var compact = false
    var showsTitle = false

    var body: some View {
        Button {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { isOn.toggle() }
        } label: {
            HStack(spacing:6) {
                if showsTitle {Text(title).font(.system(size:12)).foregroundStyle(UITheme.color("text.primary"))}
                Capsule()
                    .fill(UITheme.color(isOn ? "switch.on" : "switch.off"))
                    .overlay { Capsule().strokeBorder(UITheme.color("overlay.ink").opacity(0.12), lineWidth: 1) }
                    .overlay(alignment: isOn ? .trailing : .leading) {
                        Circle()
                            .fill(UITheme.color(isOn ? "switch.thumbOn" : "switch.thumbOff"))
                            .frame(width: compact ? 9 : 12, height: compact ? 9 : 12)
                            .padding(.horizontal, 2)
                    }
                    .frame(width: compact ? 24 : 30, height: compact ? 13 : 16)
                    .opacity(isEnabled ? 1 : 0.45)
                    .frame(width: compact ? 26 : 32, height: compact ? 16 : 22)
            }
                .contentShape(Rectangle())
                .transaction {
                    $0.animation = nil
                    $0.disablesAnimations = true
                }
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        // Keep native switch semantics and the same binding for VoiceOver,
        // without using the native glass switch for visual presentation.
        .accessibilityRepresentation {
            Toggle(title, isOn: $isOn).toggleStyle(.switch)
        }
    }
}
