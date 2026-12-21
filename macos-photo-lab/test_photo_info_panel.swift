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
        let numbers=Array(repeating:[0.029124397052115544,-0.0021619662732980595,1.25e-9],count:13)
        let fields=PhotoInfo.fields(["pipeline_preset":["color_coefficients":numbers],
                                    "editor_settings":["advanced":["coefficients":numbers,"defaultCoefficients":numbers]]],recipe:true)
        precondition(fields.count==3 && fields.allSatisfy{$0.matrix != nil})
        let field=fields.first{$0.name.contains("color coefficients")}!
        let matrix=field.matrix!
        precondition(matrix.rows[0].map(\.display)==["0.02912","-0.00216","1.25e-09"])
        precondition(field.matches("0.02912") && field.matches("-0.002161966") && field.matches("1.25e-09"))
        let lines=matrix.tabSeparated.split(separator:"\n")
        precondition(lines.count==14 && lines[0]=="Term\tRed\tGreen\tBlue")
        for (index,line) in lines.dropFirst().enumerated() {
            let parts=line.split(separator:"\t")
            precondition(parts.first==Substring(RGBCoefficients.terms[index]))
            precondition(parts.dropFirst().compactMap{Double($0)}==numbers[index])
        }
        precondition(PhotoInfo.fields(["coefficients":numbers])[0].matrix==nil)
        precondition(PhotoInfo.fields(["color_coefficients":[[1,2]]],recipe:true)[0].matrix==nil)
        for width in [280.0,420.0] {
            let table=CoefficientTable(title:field.name,matrix:matrix).frame(width:width)
            let size=NSHostingView(rootView:table).fittingSize
            precondition(size.width<=width+1 && (220...330).contains(size.height),"Unexpected matrix size \(size)")
        }
        let recipe=PhotoInfo.Section(title:"Full Studio recipe",icon:"tag",
            fields:section("Recipe",161).fields+[field],expanded:false)
        let info=PhotoInfo(sections:[section("Camera & capture",9,open:true),section("Studio edits",12,open:true),
                                     section("File",4),section("EXIF",43),section("XMP",75),recipe])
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
        layout([],query:"color coefficients")
        precondition(doc.frame.height<initial)
        layout([],query:"Field 1")
        layout([])
        precondition(abs(doc.frame.height-initial)<1)
        print("Photo Info scroll layout settles after repeated File, EXIF, full recipe and search changes")
    }
}
