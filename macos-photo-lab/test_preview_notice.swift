import AppKit
import SwiftUI

@main struct PreviewNoticeTests {
    @MainActor static func main() {
        _=NSApplication.shared
        let center=PreviewNoticeCenter()
        func render()->CGImage {
            ImageRenderer(content:Color.black.frame(width:600,height:400)
                .overlay(alignment:.top){PreviewNoticeOverlay(center:center)}).cgImage!
        }
        func wait(_ seconds:Double) {RunLoop.main.run(until:Date().addingTimeInterval(seconds))}
        let baseline=render()
        center.show("Pasted adjustments",duration:0.03)
        center.show("Copied adjustments",duration:0.2)
        wait(0.06)
        precondition(center.notice?.text=="Copied adjustments","Old timer must not clear newer feedback")
        wait(0.2);precondition(center.notice==nil)
        let folder=URL(fileURLWithPath:"/tmp/Export Folder",isDirectory:true)
        let one=folder.appendingPathComponent("photo.jpg")
        let two=folder.appendingPathComponent("another.heic")
        center.reportSave(outputs:[one],folder:folder,errors:[])
        precondition(center.notice?.text=="Saved to "+one.path && center.notice?.isError==false)
        let saved=render()
        precondition(saved.width==baseline.width && saved.height==baseline.height)
        let image=NSBitmapImageRep(cgImage:saved)
        let top=image.colorAt(x:300,y:25)!.usingColorSpace(.deviceRGB)!
        let bottom=image.colorAt(x:300,y:375)!.usingColorSpace(.deviceRGB)!
        precondition(top.redComponent>bottom.redComponent,"The notice is drawn at the top")
        center.reportSave(outputs:[one,two],folder:folder,errors:[])
        precondition(center.notice?.text=="Saved 2 photos to "+folder.path)
        center.reportSave(outputs:[one],folder:folder,errors:["another.heic: disk full"])
        precondition(center.notice?.isError==true && center.notice!.text.contains(one.path) && center.notice!.text.contains("disk full"))
        let failure=render()
        precondition(failure.width==baseline.width && failure.height==baseline.height)
        center.show("Error",isError:true,duration:0.01)
        wait(0.05);precondition(center.notice?.text=="Error")
        center.dismiss();precondition(center.notice==nil)
        center.reportSave(outputs:[],folder:folder,errors:["disk full"])
        precondition(center.notice?.text=="Save failed:\ndisk full" && center.notice?.isError==true)
        print("Shared top-of-image notices, stable layout, save destinations, partial failures, timers and dismissal verified")
    }
}
