import AppKit
import SwiftUI

@main struct PhotoInfoPanelTests {
    @MainActor static func main() {
        _=NSApplication.shared
        // A layout loop blocks the main run loop, including any main-queue timer.
        alarm(20)
        defer {alarm(0)}
        func section(_ name:String,_ count:Int,open:Bool=false)->PhotoInfo.Section {
            let fields=(0..<count).map {index in
                PhotoInfo.Field("Field \(index)",index==0 ? String(repeating:"Long metadata value ",count:6):"Value \(index)")
            }
            return PhotoInfo.Section(title:name,icon:"tag",fields:fields,expanded:open)
        }
        let info=PhotoInfo(sections:[section("Camera & capture",9,open:true),section("Studio edits",12,open:true),
                                     section("File",4),section("EXIF",43),section("XMP",75),section("Full Studio recipe",162)])
        let host=NSHostingView(rootView:PhotoInfoSections(filename:"Sample.jpg",info:info,query:"",toggled:.constant([])))
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:339,height:520),styleMask:.borderless,backing:.buffered,defer:false)
        window.contentView=host
        func layout(_ toggled:Set<String>,query:String="") {
            host.rootView=PhotoInfoSections(filename:"Sample.jpg",info:info,query:query,toggled:.constant(toggled))
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until:Date().addingTimeInterval(0.04))
            host.layoutSubtreeIfNeeded()
        }
        layout([])
        func scrollView(_ view:NSView)->NSScrollView? {
            if let scroll=view as? NSScrollView {return scroll}
            return view.subviews.lazy.compactMap(scrollView).first
        }
        guard let scroll=scrollView(host),let doc=scroll.documentView else {fatalError("Missing metadata scroll view")}
        let initial=doc.frame.height
        precondition(initial>scroll.contentView.bounds.height)
        for _ in 0..<3 {
            doc.scroll(NSPoint(x:0,y:initial-400))
            layout(["File"])
            let file=doc.frame.height
            precondition(file>initial)
            layout(["File","EXIF"])
            precondition(doc.frame.height>file+500)
            layout(["EXIF"])
            layout([])
            precondition(abs(doc.frame.height-initial)<1)
        }
        layout(["Full Studio recipe"])
        precondition(doc.frame.height>initial+2000)
        layout([],query:"Field 1")
        layout([])
        precondition(abs(doc.frame.height-initial)<1)
        print("Photo Info scroll layout settles after repeated File, EXIF, full recipe and search changes")
    }
}
