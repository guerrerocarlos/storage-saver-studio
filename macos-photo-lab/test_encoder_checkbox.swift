import AppKit
import SwiftUI

@main struct EncoderCheckboxTests {
    @MainActor static func main() {
        _=NSApplication.shared
        var enabled=true
        let binding=Binding(get:{enabled},set:{enabled=$0})
        let control=EncoderCheckbox(title:"Opt.",fullName:"Optimized",detail:"Huffman tables",isOn:binding)
        let coordinator=control.makeCoordinator()
        let button=control.makeNativeButton(target:coordinator,action:#selector(EncoderCheckbox.Coordinator.changed(_:)))
        precondition(button.toolTip=="Optimized — Huffman tables")
        precondition(button.title=="Opt." && button.state == .on)
        button.state = .off
        coordinator.changed(button)
        precondition(!enabled)
        let progressive=EncoderCheckbox(title:"Prog.",fullName:"Progressive",detail:"JPEG scans",isOn:binding)
        let other=progressive.makeNativeButton(target:nil,action:nil)
        precondition(other.toolTip=="Progressive — JPEG scans" && other.title=="Prog." && other.state == .off)
        precondition(button.fittingSize.width>0 && other.fittingSize.width>0)
        var depth=0
        let popup=EncoderPopup(fullName:"TU intra depth",detail:"Maximum subdivision depth",
                               options:[("Default",0),("1",1),("2",2)],
                               selection:Binding(get:{depth},set:{depth=$0}))
        let popupAction=popup.makeCoordinator()
        let menu=popup.makeNativeButton(target:popupAction,action:#selector(EncoderPopupAction.changed(_:)))
        precondition(menu.toolTip=="TU intra depth — Maximum subdivision depth" && menu.titleOfSelectedItem=="Default")
        menu.selectItem(at:2);popupAction.changed(menu)
        precondition(depth==2 && menu.titleOfSelectedItem=="2")
        print("Native encoder checkbox and label-free pop-up tooltips, compact sizing and bound actions verified")
    }
}
