import Foundation
import ImageIO

/// Read only image properties, never develop the RAW or decode its pixels.
/// Each batch owns its formatter and runs on a background queue.
struct PhotoCaptureTime {
    private let parser:DateFormatter = {
        let f=DateFormatter()
        f.locale=Locale(identifier:"en_US_POSIX")
        f.calendar=Calendar(identifier:.gregorian)
        f.dateFormat="yyyy:MM:dd HH:mm:ss"
        return f
    }()

    func parse(_ value:Any?,fraction:Any?=nil,offset:Any?=nil)->Date? {
        guard let text=value as? String,text.count==19 else{return nil}
        var zone=TimeZone.current
        if let raw=offset as? String,raw.count==6,raw.first=="+" || raw.first=="-",
           raw.dropFirst(3).first==":",let hours=Int(raw.dropFirst().prefix(2)),let mins=Int(raw.suffix(2)),
           (0...14).contains(hours),(0...59).contains(mins),
           let explicit=TimeZone(secondsFromGMT:(hours*60+mins)*60*(raw.first=="-" ? -1:1)) {
            zone=explicit
        }
        parser.timeZone=zone
        guard let date=parser.date(from:text) else{return nil}
        let digits=(fraction as? String)?.prefix(while:{$0.isNumber}) ?? ""
        return date.addingTimeInterval(Double("0."+digits) ?? 0)
    }

    func read(_ url:URL,deviceDate:Date?=nil)->Date? {
        let options=[kCGImageSourceShouldCache:false] as CFDictionary
        if let source=CGImageSourceCreateWithURL(url as CFURL,options),
           let info=CGImageSourceCopyPropertiesAtIndex(source,0,options) as? [String:Any] {
            let exif=info[kCGImagePropertyExifDictionary as String] as? [String:Any] ?? [:]
            for suffix in ["Original","Digitized"] {
                if let date=parse(exif["DateTime"+suffix],
                                  fraction:exif["SubsecTime"+suffix] ?? exif["SubSecTime"+suffix],
                                  offset:exif["OffsetTime"+suffix]) {return date}
            }
            if let deviceDate {return deviceDate}
            if let tiff=info[kCGImagePropertyTIFFDictionary as String] as? [String:Any],
               let date=parse(tiff["DateTime"],fraction:exif["SubsecTime"],offset:exif["OffsetTime"]) {return date}
        }
        if let deviceDate {return deviceDate}
        let attributes=try? FileManager.default.attributesOfItem(atPath:url.path)
        return attributes?[.modificationDate] as? Date ?? attributes?[.creationDate] as? Date
    }

    func dates(for urls:[URL],deviceDates:[URL:Date]=[:])->[URL:Date] {
        var result=[URL:Date]()
        for url in Set(urls) {
            if Task.isCancelled {break}
            result[url]=autoreleasepool {read(url,deviceDate:deviceDates[url])}
        }
        return result
    }

    static func precedes(_ left:Date?,_ right:Date?,_ a:String,_ b:String)->Bool {
        if left != right {return (left ?? .distantPast) < (right ?? .distantPast)}
        return a.localizedStandardCompare(b) == .orderedAscending
    }
}


enum FilmstripSizing {
    static let minimum=50.0
    static let maximum=256.0
    static let initial=128.0
    static func clamped(_ height:Double)->Double {max(minimum,min(maximum,height))}
    static func resized(from height:Double,verticalDrag:Double)->Double {clamped(height-verticalDrag)}
}

enum ThumbnailPhase:Equatable {
    case original,pending,rendering,complete
}
struct ThumbnailRenderState {
    private(set) var revision=0
    private(set) var phase:ThumbnailPhase = .original
    private(set) var everRendered=false
    var exportActivity:ThumbnailPhase?
    var visiblePhase:ThumbnailPhase {
        if phase == .rendering || exportActivity == .rendering {return .rendering}
        if phase == .pending || exportActivity == .pending {return .pending}
        return phase
    }
    @discardableResult mutating func queue()->Int {
        revision+=1;phase = .pending;return revision
    }
    mutating func begin(_ expected:Int) {
        if revision==expected {phase = .rendering}
    }
    @discardableResult mutating func complete(_ expected:Int)->Bool {
        guard revision==expected else{return false}
        phase = .complete;everRendered=true;return true
    }
    mutating func failed(_ expected:Int) {
        if revision==expected {phase = .pending}
    }
    mutating func restorePreviouslyRendered() {
        everRendered=true;phase = .complete
    }
    mutating func exported() {
        everRendered=true
        if phase == .original {phase = .complete}
        exportActivity=nil
    }
}

/// Carousel-only review marks, independent of rendering and exported settings.
enum PhotoDisposition:String,Codable,Equatable {
    case unmarked,picked,rejected

    static func shortcut(_ characters:String?)->Self? {
        switch characters?.lowercased() {
        case "p","z":return .picked
        case "x":return .rejected
        case "u":return .unmarked
        default:return nil
        }
    }

    var label:String {
        switch self {
        case .unmarked:return ""
        case .picked:return "Picked"
        case .rejected:return "Rejected"
        }
    }
}

/// A display-only comparison link belonging to a particular carousel edition.
struct PhotoReference:Codable,Equatable {
    let source:URL
    var visible:Bool

    init(source:URL,visible:Bool=false) {
        self.source=source;self.visible=visible
    }
    private enum CodingKeys:String,CodingKey {case source,visible}
    init(from decoder:Decoder)throws {
        let values=try decoder.container(keyedBy:CodingKeys.self)
        source=try values.decode(URL.self,forKey:.source)
        // A legacy or externally created link without a visibility choice
        // retains its source but must not open the comparison pane.
        visible=try values.decodeIfPresent(Bool.self,forKey:.visible) ?? false
    }
}

/// RAW queue; each source retains its own editable state and session history.
enum FilmstripExportScope {
    case selection, all, picked, excludingRejected

    func includes(_ disposition:PhotoDisposition,selected:Bool)->Bool {
        switch self {
        case .selection:return selected
        case .all:return true
        case .picked:return disposition == .picked
        case .excludingRejected:return disposition != .rejected
        }
    }
}

struct FilmstripSession<State:Equatable> {
    struct Entry:Identifiable {
        let id:UUID
        let source:URL
        var state:State
        var opened=false
        var disposition:PhotoDisposition = .unmarked
        var virtualCopy:VirtualPhotoCopy?=nil
        var reference:PhotoReference?=nil
        // Only the toolbar action sets this preference. A nil flag from an
        // old manifest cannot prove that a previously visible link was manual.
        var referencePaneEnabled:Bool?=nil
        var showsReference:Bool {referencePaneEnabled==true}
        var displayName:String {virtualCopy?.displayName(for:source) ?? source.lastPathComponent}
        var captureDate:Date?=nil
        var history=EditHistory<State>()
    }
    private let inherit:(State)->State
    init(inherit:@escaping (State)->State = { $0 }) { self.inherit=inherit }
    private func effectiveState(_ entry:Entry,active:State)->State {
        if entry.id==selectedID {return active}
        return entry.opened ? entry.state:inherit(active)
    }

    private(set) var entries:[Entry]=[]
    // Keep grid membership and import order separate from the carousel.
    // Rebuild only on structural or timestamp changes, never for thumbnail frames.
    private(set) var chronologicalIDs:[UUID]=[]
    private mutating func orderCarousel() {
        let groups=Dictionary(grouping:entries.indices,by:{entries[$0].source})
        let keys=groups.map { source,indices in
            (indices:indices,date:indices.compactMap{entries[$0].captureDate}.first,
             name:source.lastPathComponent,path:source.path)
        }
        chronologicalIDs=keys.sorted { a,b in
            if a.date==b.date && a.name==b.name {return a.path<b.path}
            return PhotoCaptureTime.precedes(a.date,b.date,a.name,b.name)
        }.flatMap { group -> [UUID] in
            var ids=group.indices.map{entries[$0].id}
            if ids.count>1,let original=group.indices.firstIndex(where:{entries[$0].virtualCopy==nil}),original>0 {
                ids.insert(ids.remove(at:original),at:0)
            }
            return ids
        }
    }
    func orderedSelection(_ sources:Set<URL>)->[UUID] {
        chronologicalIDs.filter { id in
            guard let i=indices[id] else{return false}
            return sources.contains(entries[i].source)
        }
    }
    func cameraOrder(_ slots:[(id:UUID,local:URL?,date:Date?,name:String)])->[UUID] {
        let sources=Set(slots.compactMap(\.local))
        let local=orderedSelection(sources)
        let pending=slots.filter{slot in slot.local.flatMap{originalID(for:$0)}==nil}
        guard !pending.isEmpty else{return local}
        // Merge pending camera items with the already sorted local stream.
        let remote=pending.sorted{PhotoCaptureTime.precedes($0.date,$1.date,$0.name,$1.name)}
        var result=[UUID](),i=0
        for id in local {
            guard let index=indices[id] else{continue}
            let entry=entries[index]
            let name=entry.source.lastPathComponent
            while i<remote.count && PhotoCaptureTime.precedes(remote[i].date,entry.captureDate,remote[i].name,name) {
                result.append(remote[i].id)
                i+=1
            }
            result.append(id)
        }
        result.append(contentsOf:remote.dropFirst(i).map(\.id))
        return result
    }
    mutating func applyCaptureDates(_ dates:[URL:Date]) {
        guard !dates.isEmpty else{return}
        for i in entries.indices {
            if let date=dates[entries[i].source] {entries[i].captureDate=date}
        }
        orderCarousel()
    }
    private(set) var selectedID:UUID?
    private(set) var selectedIDs:Set<UUID>=[]
    private var selectionAnchor:UUID? { didSet { rangeBase = [] } }
    private var rangeBase=Set<UUID>()
    // Structure changes update these indexes; edits and thumbnail events
    // leave them untouched.
    private var indices:[UUID:Int]=[:]
    private var sourceIDs:[SourceIdentity:UUID]=[:]
    func entry(id:UUID?)->Entry? {id.flatMap{indices[$0]}.map{entries[$0]}}
    private mutating func rebuildIndices() {
        orderCarousel()
        indices=Dictionary(uniqueKeysWithValues:entries.enumerated().map{($0.element.id,$0.offset)})
        sourceIDs=Dictionary(uniqueKeysWithValues:entries.map{(SourceIdentity($0),$0.id)})
    }

    private struct SourceIdentity:Hashable {
        let source:URL
        let copyID:UUID?
        init(_ source:URL,_ copy:VirtualPhotoCopy?) {
            self.source=source.standardizedFileURL;copyID=copy?.id
        }
        init(_ entry:Entry) {self.init(entry.source,entry.virtualCopy)}
    }
    mutating func restoreEntries(_ restored:[Entry]) {
        var ids=Set<UUID>(),identities=Set<SourceIdentity>()
        entries=restored.filter{ids.insert($0.id).inserted && identities.insert(SourceIdentity($0)).inserted}.map {
            var entry=$0
            let visible=entry.showsReference
            entry.reference?.visible=visible
            return entry
        }
        rebuildIndices()
        selectedID=nil;selectedIDs=[];selectionAnchor=nil
    }

    /// Keep drop order, deduplicate identical file paths, and return the IDs
    /// in the order supplied (including already queued files).
    mutating func append(_ urls:[URL],initialState:State,dates:[URL:Date]=[:])->(ids:[UUID],added:[Entry]) {
        appendVariants(urls.map{($0,nil)},initialState:initialState,dates:dates)
    }
    mutating func appendVariants(_ variants:[(source:URL,virtualCopy:VirtualPhotoCopy?)],initialState:State,dates:[URL:Date]=[:])->(ids:[UUID],added:[Entry]) {
        var ids:[UUID]=[],added:[Entry]=[],seen=Set<UUID>()
        for variant in variants {
            let key=SourceIdentity(variant.source,variant.virtualCopy)
            if let existing=sourceIDs[key] {
                if seen.insert(existing).inserted {ids.append(existing)}
            } else {
                let entry=Entry(id:UUID(),source:key.source,state:initialState,virtualCopy:variant.virtualCopy,captureDate:dates[key.source])
                indices[entry.id]=entries.count;sourceIDs[key]=entry.id
                entries.append(entry);added.append(entry)
                seen.insert(entry.id);ids.append(entry.id)
            }
        }
        if !added.isEmpty {orderCarousel()}
        return (ids,added)
    }

    /// Copy current edits but not edit history, review flags or export association.
    /// Insert next to each source, with a fresh identity even for a duplicate of a duplicate.
    mutating func duplicateSelected(activeState:State,at time:Date=Date())->[(original:Entry,copy:Entry)] {
        var pairs:[(original:Entry,copy:Entry)]=[]
        entries=entries.flatMap {entry -> [Entry] in
            guard selectedIDs.contains(entry.id) else{return [entry]}
            let state=effectiveState(entry,active:activeState)
            let copy=Entry(id:UUID(),source:entry.source,state:state,opened:true,virtualCopy:VirtualPhotoCopy(createdAt:time),reference:entry.reference,referencePaneEnabled:entry.referencePaneEnabled,captureDate:entry.captureDate)
            pairs.append((entry,copy))
            return [entry,copy]
        }
        rebuildIndices()
        return pairs
    }

    @discardableResult mutating func setReference(_ reference:PhotoReference?,for id:UUID)->Bool {
        guard let index=indices[id] else{return false}
        var link=reference
        // Attaching/replacing a file is independent of the user's pane choice.
        link?.visible=entries[index].showsReference
        guard entries[index].reference != link else{return false}
        entries[index].reference=link
        return true
    }
    @discardableResult mutating func setReferenceVisibility(_ visible:Bool,for id:UUID)->Bool {
        guard let index=indices[id],
              entries[index].referencePaneEnabled != visible else{return false}
        entries[index].referencePaneEnabled=visible
        entries[index].reference?.visible=visible
        return true
    }

    /// Explicitly imported settings must not be overwritten by first-open inheritance.
    mutating func applyImportedState(_ state:State,to id:UUID,at time:TimeInterval) {
        guard let index=indices[id] else{return}
        if entries[index].opened {
            entries[index].history.record(entries[index].state,after:state,at:time,tracking:false)
            entries[index].history.boundary()
        }
        entries[index].state=state
        entries[index].opened=true
    }

    /// Remove a legacy queue record only after its actual RAW was recovered.
    mutating func removeInactive(_ id:UUID) {
        guard id != selectedID else{return}
        if let index=indices[id] {entries.remove(at:index);rebuildIndices()}
        selectedIDs.remove(id)
        if selectionAnchor==id {selectionAnchor=selectedID}
    }

    struct Removal {
        let entries:[Entry]
        let order:[UUID]
        let active:UUID?
        let selection:Set<UUID>
        let anchor:UUID?
        var ids:Set<UUID> {Set(entries.map(\.id))}
    }
    /// Capture the current active edit and history, not the stale stored copy.
    func captureRemoval(_ ids:Set<UUID>,activeState:State,activeHistory:EditHistory<State>)->Removal? {
        var removed=entries.filter{ids.contains($0.id)}
        guard !removed.isEmpty else{return nil}
        if let index=removed.firstIndex(where:{$0.id==selectedID}) {
            removed[index].state=activeState
            removed[index].history=activeHistory
            removed[index].history.boundary()
            removed[index].opened=true
        }
        return Removal(entries:removed,order:entries.map(\.id),active:selectedID,selection:selectedIDs,anchor:selectionAnchor)
    }
    /// Reinsert only existing, nonduplicated sources relative to surviving
    /// neighbors. Keep the current active ID until the model switches photos,
    /// so the surviving photo's latest edit history is saved correctly.
    @discardableResult mutating func restoreRemoval(_ removal:Removal,available:Set<UUID>)->(restored:Set<UUID>,preferred:UUID?) {
        var restored:[UUID:Entry]=[:]
        var identities=Set(sourceIDs.keys)
        for entry in removal.entries where available.contains(entry.id) {
            guard indices[entry.id]==nil,identities.insert(SourceIdentity(entry)).inserted else{continue}
            restored[entry.id]=entry
        }
        guard !restored.isEmpty else{return ([],nil)}
        // A run of restored entries goes just before the next surviving
        // old entry. A trailing run goes after the last surviving old
        // entry (not after any newly inserted copies). Rebuild once rather
        // than searching and inserting into the array for every deletion.
        var before:[UUID:[Entry]]=[:],pending:[Entry]=[]
        var lastSurvivor:UUID?
        for id in removal.order {
            if let entry=restored[id] {pending.append(entry)}
            else if indices[id] != nil {
                if !pending.isEmpty {before[id]=pending;pending=[]}
                lastSurvivor=id
            }
        }
        var ordered:[Entry]=[]
        ordered.reserveCapacity(entries.count+restored.count)
        if lastSurvivor==nil {ordered.append(contentsOf:pending)}
        for entry in entries {
            if let inserted=before[entry.id] {ordered.append(contentsOf:inserted)}
            ordered.append(entry)
            if entry.id==lastSurvivor {ordered.append(contentsOf:pending)}
        }
        entries=ordered;rebuildIndices()
        let present=Set(indices.keys),restoredIDs=Set(restored.keys)
        selectedIDs=removal.selection.intersection(present)
        if selectedIDs.isEmpty {selectedIDs=restoredIDs}
        let preferred=removal.active.flatMap{present.contains($0) ? $0:nil} ??
            entries.first(where:{restoredIDs.contains($0.id)})?.id
        selectionAnchor=removal.anchor.flatMap{present.contains($0) ? $0:nil} ?? preferred
        return (restoredIDs,preferred)
    }

    /// Removes references only; if the active source disappears, suggest its nearest surviving neighbor.
    mutating func remove(_ ids:Set<UUID>)->UUID? {
        let activeIndex=selectedID.flatMap{indices[$0]}
        let activeRemoved=selectedID.map{ids.contains($0)} ?? false
        let nextIndex=activeIndex.map{index in entries.prefix(index).filter{!ids.contains($0.id)}.count}
        entries.removeAll{ids.contains($0.id)};rebuildIndices()
        selectedIDs.subtract(ids)
        if activeRemoved {selectedID=nil}
        if let anchor=selectionAnchor,ids.contains(anchor) {selectionAnchor=selectedID}
        guard activeRemoved,!entries.isEmpty else{return nil}
        return entries[min(nextIndex ?? 0,entries.count-1)].id
    }

    mutating func deactivate(storing state:State,history:EditHistory<State>) {
        if let previous=selectedID.flatMap({indices[$0]}) {
            entries[previous].state=state
            entries[previous].history=history
            entries[previous].history.boundary()
        }
        selectedID=nil;selectedIDs=[];selectionAnchor=nil
    }

    func originalID(for source:URL)->UUID? {sourceIDs[SourceIdentity(source,nil)]}

    mutating func selectOnly(_ id:UUID) {
        if indices[id] != nil {selectedIDs=[id];selectionAnchor=id}
    }
    mutating func selectAll(in order:[UUID]?=nil) {
        rangeBase=[]
        selectedIDs=order.map{Set($0).intersection(indices.keys)} ?? Set(entries.map(\.id))
    }
    /// Add or remove a noncontiguous selection. Keep one selected photo
    /// while editing, and return the photo that should be active.
    mutating func toggleSelection(_ id:UUID,active:UUID?)->UUID? {
        guard indices[id] != nil else{return active}
        if selectedIDs.contains(id) {
            guard selectedIDs.count>1 else{return id}
            selectedIDs.remove(id)
            let next=active.flatMap{selectedIDs.contains($0) ? $0:nil}
                ?? entries.first(where:{selectedIDs.contains($0.id)})?.id
            selectionAnchor=next
            rangeBase=selectedIDs
            return next
        }
        selectionAnchor=id;rangeBase=selectedIDs;selectedIDs.insert(id)
        return id
    }
    /// Assign the same review state to the selection, including explicit unmark.
    @discardableResult mutating func setDisposition(_ mark:PhotoDisposition)->Bool {
        var changed=false
        for id in selectedIDs {
            guard let index=indices[id],entries[index].disposition != mark else{continue}
            entries[index].disposition=mark
            changed=true
        }
        return changed
    }
    func neighbor(from id:UUID?,direction:Int)->UUID? {
        guard !entries.isEmpty,direction != 0 else{return nil}
        guard let index=id.flatMap({indices[$0]}) else{return entries.first?.id}
        let next=index+(direction<0 ? -1:1)
        return entries.indices.contains(next) ? entries[next].id:nil
    }
    mutating func selectRange(to id:UUID,in order:[UUID]?=nil,extending:Bool=false) {
        // Keyboard extension keeps earlier Command-clicks outside the moving range.
        let preserved=extending ? rangeBase.intersection(selectedIDs):[]
        defer {
            rangeBase=preserved
            selectedIDs.formUnion(preserved)
        }
        if let order {
            let anchor=selectionAnchor ?? selectedID ?? id
            guard let a=order.firstIndex(of:anchor),let b=order.firstIndex(of:id) else{selectOnly(id);return}
            selectionAnchor=anchor
            selectedIDs=Set(order[min(a,b)...max(a,b)]).intersection(indices.keys)
            return
        }
        guard let end=indices[id] else{return}
        let anchor=selectionAnchor ?? selectedID ?? id
        guard let start=indices[anchor] else{selectOnly(id);return}
        selectionAnchor=anchor
        selectedIDs=Set(entries[min(start,end)...max(start,end)].map(\.id))
    }
    /// Highlighted selection may precede activated/decoded source while busy.
    /// Copy must follow the clicked selection, not the old preview.
    func clipboardSource(activeState:State,preferredID:UUID?=nil)->(entry:Entry,state:State)? {
        let id=preferredID.flatMap{selectedIDs.contains($0) ? $0:nil}
            ?? selectedID.flatMap{selectedIDs.contains($0) ? $0:nil}
            ?? entries.first(where:{selectedIDs.contains($0.id)})?.id
        guard let entry=self.entry(id:id) else{return nil}
        return (entry,effectiveState(entry,active:activeState))
    }

    /// Apply a synchronized edit to every selected photo except the active one.
    /// A previously unopened target inherits the active state before the edit.
    mutating func updateSelectedOthers(inheriting state:State,at time:TimeInterval,tracking:Bool,
                                       transform:(State)->State)->[Entry] {
        var changed:[Entry]=[]
        for i in entries.indices where selectedIDs.contains(entries[i].id) && entries[i].id != selectedID {
            let before=effectiveState(entries[i],active:state)
            let after=transform(before)
            guard after != before || !entries[i].opened else{continue}
            entries[i].opened=true
            entries[i].state=after
            entries[i].history.record(before,after:after,at:time,tracking:tracking)
            changed.append(entries[i])
        }
        return changed
    }
    /// Resolve the current carousel once for the whole Save menu. Pending
    /// camera slots have no library entry yet and cannot be exported.
    func batchExportScopes(in order:[UUID]?=nil)->Set<FilmstripExportScope> {
        let local=order?.compactMap {indices[$0]}
        let count=local?.count ?? entries.count
        let marks=(0..<count).lazy.map { entries[local?[$0] ?? $0].disposition }
        return Set([FilmstripExportScope.all,.excludingRejected,.picked].filter { scope in
            marks.contains { scope.includes($0,selected:false) }
        })
    }

    /// Active edits are current; previously opened photos retain their own
    /// state. Unopened photos use the latest active adjustments.
    func exportItems(activeState:State,scope:FilmstripExportScope = .selection)->[(entry:Entry,state:State)] {
        entries.filter { scope.includes($0.disposition,selected:selectedIDs.contains($0.id)) }.map {
            ($0, effectiveState($0,active:activeState))
        }
    }

    mutating func select(_ id:UUID,storing state:State,history:EditHistory<State>)->Entry? {
        guard id != selectedID,let target=indices[id] else{return nil}
        if let previous=selectedID.flatMap({indices[$0]}) {
            entries[previous].state=state
            var savedHistory=history
            savedHistory.boundary()
            entries[previous].history=savedHistory
        }
        if !entries[target].opened {
            entries[target].state=inherit(state)
            entries[target].opened=true
        }
        selectedID=id
        return entries[target]
    }
}
