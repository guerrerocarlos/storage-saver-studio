import AppKit
import SwiftUI
private final class PointingButton:NSButton {
    override func resetCursorRects() {super.resetCursorRects();if isEnabled {addCursorRect(bounds,cursor:.pointingHand)}}
}
private final class PointingPopup:NSPopUpButton {
    override func resetCursorRects() {super.resetCursorRects();if isEnabled {addCursorRect(bounds,cursor:.pointingHand)}}
}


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
        let button=PointingButton(checkboxWithTitle:title,target:target,action:action)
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

/// A label-free encoder pop-up with a native hover tooltip and an explicit
/// accessibility label. The selected value remains the actual typed option.
final class EncoderPopupAction:NSObject {
    var onSelection:(Int)->Void={_ in}
    @objc func changed(_ sender:NSPopUpButton){onSelection(sender.indexOfSelectedItem)}
}
struct EncoderPopup<Value:Equatable>:NSViewRepresentable {
    let fullName:String
    let detail:String
    let options:[(title:String,value:Value)]
    @Binding var selection:Value

    func makeCoordinator()->EncoderPopupAction {let action=EncoderPopupAction();bind(action);return action}
    private func bind(_ action:EncoderPopupAction) {
        let binding=$selection,options=self.options
        action.onSelection={index in
            guard options.indices.contains(index) else{return}
            binding.wrappedValue=options[index].value
        }
    }
    func makeNativeButton(target:AnyObject?,action:Selector?)->NSPopUpButton {
        let button=PointingPopup(frame:.zero,pullsDown:false)
        button.controlSize = .small
        button.font=NSFont.systemFont(ofSize:NSFont.smallSystemFontSize)
        button.focusRingType = .none
        button.toolTip=fullName+" — "+detail
        button.setAccessibilityLabel(fullName)
        button.addItems(withTitles:options.map(\.title))
        button.selectItem(at:options.firstIndex(where:{$0.value==selection}) ?? -1)
        button.target=target;button.action=action
        button.sizeToFit()
        return button
    }
    func makeNSView(context:Context)->NSPopUpButton {
        makeNativeButton(target:context.coordinator,action:#selector(EncoderPopupAction.changed(_:)))
    }
    func updateNSView(_ button:NSPopUpButton,context:Context) {
        bind(context.coordinator)
        let index=options.firstIndex(where:{$0.value==selection}) ?? -1
        if button.indexOfSelectedItem != index {button.selectItem(at:index)}
    }
    func sizeThatFits(_ proposal:ProposedViewSize,nsView:NSPopUpButton,context:Context)->CGSize? {
        nsView.fittingSize
    }
}
