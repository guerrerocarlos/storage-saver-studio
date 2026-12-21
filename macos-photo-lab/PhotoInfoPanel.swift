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
                        PhotoInfoCard(section:section,query:query,expanded:open) {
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
    let query:String
    private var searching:Bool {!query.isEmpty}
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
                    } else if let curve=field.curve {
                        RecipeToneCurve(title:field.name,curve:curve,query:query).id(field.name)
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

struct RecipeToneCurve:View {
    let title:String
    let curve:PhotoInfo.ToneCurve
    var query=""
    @State private var selected:Int?
    private let inset:CGFloat=8

    private func copyPairs() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(curve.tabSeparated,forType:.string)
    }

    var body:some View {
        let index=min(selected ?? curve.matchingPoint(query) ?? curve.nearest(to:0.5),curve.points.count-1)
        let pair=curve.pairs[index]
        VStack(alignment:.leading,spacing:5) {
            HStack {
                Text(verbatim:title).font(.system(size:12,weight:.medium))
                Spacer(minLength:4)
                Button(action:copyPairs) {Image(systemName:"doc.on.doc")}
                    .buttonStyle(.plain).focusEffectDisabled()
                    .accessibilityLabel("Copy tone curve")
                    .help("Copy all tone input and output pairs at full precision as a tab-separated table")
            }
            VStack(spacing:0) {
                GeometryReader {geo in
                    Canvas {context,size in
                        let box=CGRect(origin:.zero,size:size).insetBy(dx:inset,dy:inset)
                        let transform=CGAffineTransform(a:box.width,b:0,c:0,d:-box.height,tx:box.minX,ty:box.maxY)
                        let ink=UITheme.color("text.primary")
                        var grid=Path()
                        for i in 0...4 {
                            let t=CGFloat(i)/4
                            grid.move(to:CGPoint(x:t,y:0));grid.addLine(to:CGPoint(x:t,y:1))
                            grid.move(to:CGPoint(x:0,y:t));grid.addLine(to:CGPoint(x:1,y:t))
                        }
                        context.stroke(grid.applying(transform),with:.color(ink.opacity(0.12)),lineWidth:0.7)
                        var identity=Path()
                        identity.move(to:.zero);identity.addLine(to:CGPoint(x:1,y:1))
                        context.stroke(identity.applying(transform),with:.color(ink.opacity(0.45)),style:StrokeStyle(lineWidth:1,dash:[4,4]))
                        context.stroke(curve.path.applying(transform),with:.color(ink),lineWidth:1.6)
                        let p=curve.points[index].applying(transform)
                        var guides=Path()
                        guides.move(to:CGPoint(x:box.minX,y:p.y));guides.addLine(to:p)
                        guides.addLine(to:CGPoint(x:p.x,y:box.maxY))
                        context.stroke(guides,with:.color(ink.opacity(0.5)),lineWidth:1)
                        context.fill(Path(ellipseIn:CGRect(x:p.x-3.5,y:p.y-3.5,width:7,height:7)),with:.color(ink))
                    }
                    .contentShape(Rectangle())
                    .onContinuousHover {phase in
                        if case .active(let point)=phase {
                            let next=curve.nearest(to:(point.x-inset)/max(1,geo.size.width-2*inset))
                            if next != selected {selected=next}
                        }
                    }
                    .help("Input runs left to right. Output runs bottom to top. The dashed line shows unchanged tones.")
                }.frame(height:136)
                Divider()
                HStack(spacing:4) {
                    reading("Tone in",pair.input)
                    Image(systemName:"arrow.right").foregroundStyle(UITheme.color("text.secondary"))
                    reading("Tone out",pair.output)
                    Button {selected=index-1} label:{Image(systemName:"chevron.left")}
                        .disabled(index==0).accessibilityLabel("Previous tone point")
                    Text("\(index+1)/\(curve.points.count)").monospacedDigit()
                    Button {selected=index+1} label:{Image(systemName:"chevron.right")}
                        .disabled(index==curve.points.count-1).accessibilityLabel("Next tone point")
                }.font(.caption).buttonStyle(.plain).focusEffectDisabled()
                 .padding(.horizontal,8).padding(.vertical,6)
            }.background(UITheme.color("window.chrome"),in:RoundedRectangle(cornerRadius:6))
        }.contextMenu {Button("Copy tone curve",action:copyPairs)}
         .onChange(of:query) {selected=nil}
    }

    private func reading(_ label:String,_ cell:PhotoInfo.Cell)->some View {
        VStack(spacing:2) {
            Text(label).foregroundStyle(UITheme.color("text.secondary"))
            Text(verbatim:cell.display).font(.system(size:11,design:.monospaced))
                .lineLimit(1).minimumScaleFactor(0.8).accessibilityLabel(cell.exact)
        }.frame(maxWidth:.infinity).help(cell.exact)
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
