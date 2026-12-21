import SwiftUI

struct PhotoInfoPanel:View {
    let original:URL?
    let export:URL?
    let revision:Int
    @State private var showExport=true
    @State private var query=""

    var body:some View {
        VStack(spacing:8) {
            if let original {
                let url=showExport ? export ?? original:original
                if let export,export != original {
                    Picker("Inspect metadata",selection:$showExport) {
                        Text("Original").tag(false)
                        Text("Saved export").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().focusEffectDisabled()
                }
                HStack(spacing:6) {
                    Image(systemName:"magnifyingglass")
                    TextField("Search metadata",text:$query).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button {query=""} label:{Image(systemName:"xmark.circle.fill")}
                            .buttonStyle(.plain).accessibilityLabel("Clear search")
                    }
                }.padding(7).background(UITheme.color("window.card"),in:RoundedRectangle(cornerRadius:7))
                PhotoInfoDetails(url:url,query:query.trimmingCharacters(in:.whitespacesAndNewlines))
                    .id(url).id(showExport ? revision:0)
            } else {
                Text("Select a photo to see its metadata.").foregroundStyle(UITheme.color("text.secondary"))
            }
        }.padding(10).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
    }
}

private struct PhotoInfoDetails:View {
    let url:URL
    let query:String
    @State private var info:PhotoInfo?
    @State private var toggled:Set<String>=[]

    var body:some View {
        PhotoInfoSections(filename:url.lastPathComponent,info:info,query:query,toggled:$toggled)
        .task {
            try? await Task.sleep(for:.milliseconds(70))
            guard !Task.isCancelled,let result=await PhotoInfoReader.shared.read(url),!Task.isCancelled else{return}
            info=result
        }
    }
}

struct PhotoInfoSections:View {
    let filename:String
    let info:PhotoInfo?
    let query:String
    @Binding var toggled:Set<String>

    var body:some View {
        ScrollView {
            // LazyVStack can repeatedly invalidate its scroll placement when a
            // card grows across the viewport edge. Lay out the few section
            // headers directly and only construct rows for open sections.
            VStack(alignment:.leading,spacing:8) {
                Text(verbatim:filename).font(.headline).textSelection(.enabled)
                if let info {
                    Text(info.subtitle).foregroundStyle(UITheme.color("text.secondary")).monospacedDigit()
                    if let message=info.message {Text(message)}
                    let sections=info.sections.compactMap { section -> PhotoInfo.Section? in
                        if query.isEmpty || section.title.localizedCaseInsensitiveContains(query) {return section}
                        let matches=section.fields.filter{$0.matches(query)}
                        return matches.isEmpty ? nil:PhotoInfo.Section(title:section.title,icon:section.icon,fields:matches,expanded:true)
                    }
                    if sections.isEmpty && !query.isEmpty {Text("No matching metadata")}
                    ForEach(sections,id:\.title) {section in
                        let open=section.expanded != toggled.contains(section.title)
                        PhotoInfoCard(section:section,searching:!query.isEmpty,expanded:open) {
                            toggled.formSymmetricDifference([section.title])
                        }
                    }
                } else {
                    ProgressView("Reading metadata…").controlSize(.small)
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
        }
    }
}

private struct PhotoInfoCard:View {
    let section:PhotoInfo.Section
    let searching:Bool
    let expanded:Bool
    let toggle:()->Void

    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            Button(action:toggle) {
                HStack(spacing:6) {
                    Image(systemName:section.icon).frame(width:16)
                    Text(section.title).fontWeight(.semibold)
                    Spacer()
                    if !searching {
                        Image(systemName:expanded ? "chevron.down":"chevron.right").font(.caption)
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).focusEffectDisabled().disabled(searching)
            if expanded || searching {
                Divider()
                ForEach(section.fields.indices,id:\.self) {index in
                    let field=section.fields[index]
                    if let matrix=field.matrix {
                        CoefficientTable(title:field.name,matrix:matrix)
                    } else {
                        HStack(alignment:.firstTextBaseline,spacing:8) {
                            Text(verbatim:field.name).foregroundStyle(UITheme.color("text.secondary"))
                                .frame(width:110,alignment:.leading)
                            Text(verbatim:field.value).monospacedDigit().textSelection(.enabled)
                                .frame(maxWidth:.infinity,alignment:.trailing).multilineTextAlignment(.trailing)
                        }.font(.system(size:12)).fixedSize(horizontal:false,vertical:true)
                         .contextMenu {
                             Button("Copy value") {
                                 NSPasteboard.general.clearContents()
                                 NSPasteboard.general.setString(field.value,forType:.string)
                             }
                         }
                    }
                }
            }
        }.padding(10).background(UITheme.color("window.card"),in:RoundedRectangle(cornerRadius:9))
    }
}

struct CoefficientTable:View {
    let title:String
    let matrix:PhotoInfo.CoefficientMatrix

    private func copyMatrix() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(matrix.tabSeparated,forType:.string)
    }

    var body:some View {
        VStack(alignment:.leading,spacing:4) {
            HStack {
                Text(verbatim:title).font(.system(size:12,weight:.medium))
                Spacer(minLength:4)
                Button(action:copyMatrix) {Image(systemName:"doc.on.doc")}
                    .buttonStyle(.plain).focusEffectDisabled()
                    .accessibilityLabel("Copy matrix")
                    .help("Copy full-precision coefficients as a tab-separated table")
            }
            VStack(spacing:0) {
                HStack(spacing:4) {
                    Text("Term").frame(width:36,alignment:.leading)
                    ForEach(RGBCoefficients.channels,id:\.self) {channel in
                        Text(channel).frame(maxWidth:.infinity,alignment:.trailing)
                    }
                }.font(.caption.weight(.semibold)).foregroundStyle(UITheme.color("text.secondary"))
                 .padding(.horizontal,6).padding(.vertical,4)
                Divider()
                ForEach(matrix.rows.indices,id:\.self) {row in
                    HStack(spacing:4) {
                        Text(RGBCoefficients.shortTerms[row])
                            .frame(width:36,alignment:.leading)
                            .foregroundStyle(UITheme.color("text.secondary"))
                            .help(RGBCoefficients.terms[row])
                        ForEach(matrix.rows[row].indices,id:\.self) {column in
                            let cell=matrix.rows[row][column]
                            Text(verbatim:cell.display)
                                .lineLimit(1).minimumScaleFactor(0.8)
                                .frame(maxWidth:.infinity,alignment:.trailing)
                                .help(cell.exact)
                                .accessibilityLabel("\(RGBCoefficients.terms[row]), \(RGBCoefficients.channels[column]), \(cell.exact)")
                        }
                    }.font(.system(size:11,design:.monospaced))
                     .padding(.horizontal,6).padding(.vertical,2)
                     .background(UITheme.color("overlay.ink").opacity(row.isMultiple(of:2) ? 0.045:0))
                }
            }.background(UITheme.color("window.chrome"),in:RoundedRectangle(cornerRadius:6))
        }.contextMenu {
            Button("Copy matrix",action:copyMatrix)
        }
    }
}
