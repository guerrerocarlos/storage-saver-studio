import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct AuxiliaryMapButton:View {
    let source:URL?
    @Binding var hdrStrength:Double
    @State private var kinds:[AuxiliaryMapKind]=[]
    @State private var shown=false
    var body:some View {
        Group {
            if let source,!kinds.isEmpty {
                Button {shown.toggle()} label:{Image(systemName:"square.3.layers.3d").padding(.horizontal,8).frame(height:28)}.pointingCursor()
                    .buttonStyle(.plain).help("Embedded auxiliary maps")
                    .popover(isPresented:$shown){AuxiliaryMapInspector(source:source,kinds:kinds,hdrStrength:$hdrStrength)}
            }
        }.task(id:source) {
            shown=false;kinds=[]
            guard let source else{return}
            let result=await Task.detached(priority:.utility){AuxiliaryImage.available(source)}.value
            if !Task.isCancelled{kinds=result}
        }
    }
}
private struct AuxiliaryMapInspector:View {
    let source:URL
    let kinds:[AuxiliaryMapKind]
    @Binding var hdrStrength:Double
    @State private var selected:AuxiliaryMapKind = .hdr
    @State private var map:AuxiliaryImage.Map?
    @State private var brightness=0.0
    @State private var contrast=1.0
    @State private var invert=false
    @State private var message=""
    @State private var calibrated=false
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Embedded auxiliary maps").font(.headline)
            Picker("Map",selection:$selected){ForEach(kinds){kind in Text(kind.title).tag(kind)}}.pointingCursor()
            if let map,let cg=map.image() {
                Group {
                    if invert {Image(decorative:cg,scale:1).resizable().scaledToFit().contrast(contrast).brightness(brightness).colorInvert()}
                    else {Image(decorative:cg,scale:1).resizable().scaledToFit().contrast(contrast).brightness(brightness)}
                }.frame(height:240)
                Text("\(map.nativeWidth) × \(map.nativeHeight) · source map").font(.caption).foregroundStyle(UITheme.color("text.secondary"))
            } else {Text("Loading map…").frame(height:180)}
            if selected == .hdr && calibrated {
                HStack{Text("Export HDR strength");Slider(value:$hdrStrength,in:0...2).pointingCursor().help("Scale the original calibrated HDR gain on the exported photo. 1 preserves gain, 0 removes the HDR boost.");Text(hdrStrength,format:.number.precision(.fractionLength(2)))}
                Text("HDR strength changes the exported image. The controls below change only the standalone map.").font(.caption)
            }
            if selected == .hdr && !calibrated {Text("The original has a gain map, but no usable HDR headroom. Keep the original container to preserve it.").font(.caption).foregroundStyle(UITheme.color("text.secondary"))}
            HStack{Text("Map brightness");Slider(value:$brightness,in:-1...1).pointingCursor().help("Raise or lower the displayed map pixel values. Affects only the standalone map AVIF, not the photo or original embedded map.")}
            HStack{Text("Map contrast");Slider(value:$contrast,in:0...3).pointingCursor().help("Change the separation between dark and light map values. 1 is unchanged; affects only the standalone map AVIF.")}
            HStack{Toggle("Invert",isOn:$invert).pointingCursor();Spacer();Button("Reset"){brightness=0;contrast=1;invert=false}.pointingCursor()}
            Text("Save the adjusted map as a separate lossless AVIF. The original and its embedded maps stay unchanged.").font(.caption).foregroundStyle(UITheme.color("text.secondary"))
            if ["jpg","jpeg","avif"].contains(source.pathExtension.lowercased()) {
                Button("Save original container…"){saveOriginal()}.pointingCursor()
            }
            Button("Save adjusted map AVIF"){save()}.pointingCursor().disabled(map==nil)
            if !message.isEmpty{Text(message).font(.caption)}
        }.padding(16).frame(width:380)
        .onAppear{if !kinds.contains(selected){selected=kinds.first ?? .hdr}}
        .task(id:selected){
            map=nil
            let kind=selected
            let result=await Task.detached(priority:.utility){(AuxiliaryImage.map(source,kind:kind),AuxiliaryImage.calibratedHDR(source) != nil)}.value
            if !Task.isCancelled{map=result.0;calibrated=result.1;message=result.0==nil ? "Map decoding failed.":""}
        }
    }
    private func saveOriginal(){
        let ext=source.pathExtension.lowercased()
        guard let type=UTType(filenameExtension:ext) else{return}
        let panel=NSSavePanel();panel.allowedContentTypes=[type];panel.nameFieldStringValue=source.deletingPathExtension().lastPathComponent+"-original."+ext
        guard panel.runModal() == .OK,let url=panel.url,url.standardizedFileURL != source.standardizedFileURL else{return}
        do{try Data(contentsOf:source).write(to:url,options:.atomic);message="Original container saved unchanged."}
        catch{message=error.localizedDescription}
    }
    private func save(){
        guard let type=UTType(filenameExtension:"avif") else{message="AVIF file type unavailable.";return}
        let panel=NSSavePanel();panel.allowedContentTypes=[type];panel.nameFieldStringValue=source.deletingPathExtension().lastPathComponent+"-"+selected.rawValue+".avif"
        guard panel.runModal() == .OK,let url=panel.url,url.resolvingSymlinksInPath() != source.resolvingSymlinksInPath() else{return}
        let kind=selected,b=brightness,c=contrast,i=invert
        Task {
            let data=await Task.detached(priority:.utility){AuxiliaryImage.map(source,kind:kind,edge:0)?.avif(brightness:b,contrast:c,invert:i)}.value
            do{guard let data else{message="Could not encode map.";return};try data.write(to:url,options:.atomic);message="Saved map AVIF."}
            catch{message=error.localizedDescription}
        }
    }
}
