import AppKit
import SwiftUI

/// Compact native checkbox with an AppKit tooltip. The tooltip is attached
/// directly to the control rather than relying on SwiftUI toolbar hit regions.
struct EncoderCheckbox:NSViewRepresentable {
    let title:String
    let fullName:String
    let detail:String
    @Binding var isOn:Bool

    final class Coordinator:NSObject {
        var parent:EncoderCheckbox
        init(_ parent:EncoderCheckbox){self.parent=parent}
        @objc func changed(_ sender:NSButton){parent.isOn=sender.state == .on}
    }
    func makeCoordinator()->Coordinator {Coordinator(self)}
    func makeNativeButton(target:AnyObject?,action:Selector?)->NSButton {
        let button=NSButton(checkboxWithTitle:title,target:target,action:action)
        button.controlSize = .small
        button.font=NSFont.systemFont(ofSize:NSFont.smallSystemFontSize)
        button.focusRingType = .none
        button.toolTip=fullName+" — "+detail
        button.setAccessibilityLabel(fullName)
        button.state=isOn ? .on:.off
        button.sizeToFit()
        return button
    }
    func makeNSView(context:Context)->NSButton {
        makeNativeButton(target:context.coordinator,action:#selector(Coordinator.changed(_:)))
    }
    func updateNSView(_ button:NSButton,context:Context) {
        context.coordinator.parent=self
        let state:NSControl.StateValue=isOn ? .on:.off
        if button.state != state {button.state=state}
    }
    func sizeThatFits(_ proposal:ProposedViewSize,nsView:NSButton,context:Context)->CGSize? {
        nsView.fittingSize
    }
}
