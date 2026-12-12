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
        let accent=UITheme.native("window.accent")
        precondition(button.bezelColor==accent && accent.redComponent==accent.greenComponent && accent.greenComponent==accent.blueComponent)
        button.state = .off
        coordinator.changed(button)
        precondition(!enabled)
        let progressive=EncoderCheckbox(title:"Prog.",fullName:"Progressive",detail:"JPEG scans",isOn:binding)
        let other=progressive.makeNativeButton(target:nil,action:nil)
        precondition(other.toolTip=="Progressive — JPEG scans" && other.title=="Prog." && other.state == .off)
        precondition(other.bezelColor==accent && button.bezelColor==accent)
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
        var raw=AdvancedSettings.defaults
        raw.wb="daylight";raw.demosaic=8;raw.highlightMode=5;raw.fbdd=1
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:340,height:100),styleMask:[.titled],backing:.buffered,defer:false)
        let row=RAWDevelopmentPopupRow(advanced:Binding(get:{raw},set:{raw=$0})).padding(22)
        window.contentView=NSHostingView(rootView:row)
        window.contentView?.layoutSubtreeIfNeeded()
        func popups(_ view:NSView)->[NSPopUpButton] {
            (view as? NSPopUpButton).map{[$0]} ?? view.subviews.flatMap(popups)
        }
        let rawMenus=popups(window.contentView!)
        precondition(rawMenus.count==4)
        let frames=rawMenus.map{$0.convert($0.bounds,to:window.contentView)}.sorted{$0.minX<$1.minX}
        precondition(frames.first!.minX>=22 && frames.last!.maxX<=318)
        precondition(zip(frames,frames.dropFirst()).allSatisfy{$0.maxX<=$1.minX},"Native popups must not overlap")
        precondition(Set(rawMenus.compactMap{$0.titleOfSelectedItem})==Set(["Daylight","VCD+AHD","Rebuild","Light"]))
        precondition(rawMenus.allSatisfy{($0.toolTip?.count ?? 0)>50})
        let whiteBalance=rawMenus.first{$0.toolTip?.hasPrefix("White balance —")==true}!
        whiteBalance.selectItem(at:1)
        _=whiteBalance.sendAction(whiteBalance.action,to:whiteBalance.target)
        precondition(raw.wb=="auto" && raw.demosaic==8 && raw.highlightMode==5 && raw.fbdd==1)
        print("Four compact RAW menus fit the minimum sidebar without overlap, expose help and preserve typed bindings")
        print("Native encoder checkbox and label-free pop-up tooltips, compact sizing and bound actions verified")
    }
}
