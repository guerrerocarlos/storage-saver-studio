import AppKit
import SwiftUI

/// One shared message area; observing it does not invalidate the rest of the
/// live viewer, and a newer message cannot be dismissed by an older timer.
final class PreviewNoticeCenter:ObservableObject {
    struct Notice:Equatable {
        let id=UUID()
        let text:String
        let isError:Bool
    }
    @Published private(set) var notice:Notice?
    private var pending:DispatchWorkItem?

    func show(_ text:String,isError:Bool=false,duration:TimeInterval=3) {
        pending?.cancel();pending=nil
        let next=Notice(text:text,isError:isError)
        notice=next
        guard !isError else{return}
        let work=DispatchWorkItem {[weak self] in
            guard self?.notice?.id==next.id else{return}
            self?.dismiss()
        }
        pending=work
        DispatchQueue.main.asyncAfter(deadline:.now()+duration,execute:work)
    }
    func dismiss() {
        pending?.cancel();pending=nil;notice=nil
    }
    deinit {pending?.cancel()}

    static func savedMessage(outputs:[URL],folder:URL)->String? {
        if outputs.count==1 {return "Saved to "+outputs[0].path}
        if outputs.count>1 {return "Saved \(outputs.count) photos to "+folder.path}
        return nil
    }
    func reportSave(outputs:[URL],folder:URL,errors:[String]) {
        let saved=Self.savedMessage(outputs:outputs,folder:folder)
        if errors.isEmpty {
            if let saved {show(saved,duration:5)}
            else {show("Save failed: no output was published.",isError:true)}
        } else {
            let title=saved.map{$0+"\nSome photos could not be saved:"} ?? "Save failed:"
            show(([title]+errors).joined(separator:"\n"),isError:true)
        }
    }
}

struct PreviewNoticeOverlay:View {
    @ObservedObject var center:PreviewNoticeCenter

    var body:some View {
        if let notice=center.notice {
            if notice.isError {
                HStack(alignment:.top,spacing:10) {
                    Image(systemName:"exclamationmark.triangle")
                        .font(.caption.weight(.semibold))
                    Text(notice.text)
                        .font(.caption.weight(.medium))
                        .lineLimit(5).truncationMode(.middle)
                        .fixedSize(horizontal:false,vertical:true)
                        .help(notice.text)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(notice.text,forType:.string)
                    } label:{Image(systemName:"doc.on.doc")}
                        .buttonStyle(.plain).help("Copy message details").accessibilityLabel("Copy message details")
                    Button {center.dismiss()} label:{Image(systemName:"xmark")}
                        .buttonStyle(.plain).help("Dismiss message").accessibilityLabel("Dismiss message")
                }
                .foregroundStyle(UITheme.color("overlay.ink"))
                .padding(.horizontal,14).padding(.vertical,9)
                .background(UITheme.color("window.chrome").opacity(0.94),in:RoundedRectangle(cornerRadius:12))
                .padding(.horizontal,12).padding(.top,12)
            } else {
                Text(notice.text)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(UITheme.color("overlay.ink"))
                    .lineLimit(2).truncationMode(.middle)
                    .padding(.horizontal,14).padding(.vertical,7)
                    .background(UITheme.color("window.chrome").opacity(0.92),in:Capsule())
                    .padding(.horizontal,12).padding(.top,12)
                    .allowsHitTesting(false)
            }
        }
    }
}
