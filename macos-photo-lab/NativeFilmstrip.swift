import AppKit
import SwiftUI

enum FilmstripClickSelection {
    case replace, range, toggle
}

/// A deliberately lightweight snapshot: no editable model, settings,
/// scrolling offset, or SwiftUI cell-hover state crosses this boundary.
struct FilmstripPresentationItem:Equatable {
    let id:UUID
    let source:URL
    let name:String
    let original:NSImage?
    let preview:NSImage?
    let exported:Bool
    let phase:ThumbnailPhase
    let rendered:Bool
    let disposition:PhotoDisposition
    let selected:Bool
    let active:Bool
    var aspect:CGFloat?=nil
    var exportedURL:URL?=nil
    var cameraOnly=false
    var cachedPreview:NSImage?=nil

    static func ==(a:Self,b:Self)->Bool {
        a.id==b.id && a.source==b.source && a.name==b.name && a.original===b.original &&
        a.preview===b.preview && a.cachedPreview===b.cachedPreview && a.exported==b.exported && a.phase==b.phase &&
        a.rendered==b.rendered && a.disposition==b.disposition && a.selected==b.selected && a.active==b.active && a.aspect==b.aspect && a.exportedURL==b.exportedURL && a.cameraOnly==b.cameraOnly
    }
    var normal:NSImage? {preview ?? (rendered ? nil:original) ?? cachedPreview}
    func imageWidth(height:CGFloat)->CGFloat {
        let size=(original ?? normal)?.size ?? NSSize(width:3,height:2)
        return max(32,min(height*3,height*(aspect ?? size.width/max(1,size.height))))
    }
    /// Keep the currently visible raster and fixed geometry, discarding
    /// the alternate hover image and all live model ownership.
    func frozen(image:NSImage?)->Self {
        let size=(original ?? preview ?? image)?.size
        let ratio=aspect ?? size.map{$0.width/max(1,$0.height)}
        return .init(id:id,source:source,name:name,original:nil,preview:image,exported:exported,
            phase:phase,rendered:rendered,disposition:disposition,selected:selected,active:active,aspect:ratio)
    }
    var accessibleTitle:String {
        var title=name+(cameraOnly ? ", on camera, waiting to sync":exported ? ", exported":", queued")
        switch phase {
        case .rendering:title += ", rendering"
        case .pending:title += ", pending render"
        default:if rendered {title += ", rendered"}
        }
        if disposition != .unmarked {title += ", "+disposition.label}
        if selected {title += ", selected"}
        if active {title += ", active"}
        return title
    }
}

/// Store a genuinely small SDR raster, never a resized view of a full
/// preview bitmap. The returned NSImage owns only the bounded thumbnail.
enum FilmstripThumbnailImage {
    static let maxEdge=384
    static func make(_ image:CGImage)->NSImage? {
        let scale=min(1,Double(maxEdge)/Double(max(image.width,image.height)))
        let w=max(1,min(maxEdge,Int((Double(image.width)*scale).rounded()))),h=max(1,min(maxEdge,Int((Double(image.height)*scale).rounded())))
        guard let space=CGColorSpace(name:CGColorSpace.sRGB),
              let context=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:space,
                bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else{return nil}
        context.interpolationQuality = .high
        context.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        guard let thumb=context.makeImage() else{return nil}
        return NSImage(cgImage:thumb,size:NSSize(width:w,height:h))
    }
}

/// Native cell: hover only swaps an already-cached NSImage. It does not
/// create SwiftUI state or ask the editor to recompute its body.
final class FilmstripNativeCell:NSView {
    private let picture=NSImageView()
    private let caption=NSTextField(labelWithString:"")
    private let mark=NSImageView()
    private let savedBadge=NSImageView()
    private let syncBadge=NSImageView()
    var showsSyncBadge:Bool {!syncBadge.isHidden}
    private let dot=NSView()
    private var item:FilmstripPresentationItem?
    private var height:CGFloat=128
    private var hovering=false
    private var themeSubscription:UITheme.Subscription?
    var displayedImage:NSImage? {picture.image}
    var showsSavedBadge:Bool {!savedBadge.isHidden}
    var photoID:UUID? {item?.id}
    var choose:((UUID,FilmstripClickSelection)->Void)?
    var reveal:((URL)->Void)?
    var interactive=true
    override var isFlipped:Bool {true}
    override init(frame:NSRect) {
        super.init(frame:frame)
        wantsLayer=true
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.wantsLayer=true
        caption.font = .systemFont(ofSize:NSFont.smallSystemFontSize)
        caption.lineBreakMode = .byTruncatingMiddle;caption.alignment = .center
        dot.wantsLayer=true;dot.layer?.cornerRadius=3.5
        mark.imageScaling = .scaleProportionallyUpOrDown
        savedBadge.imageScaling = .scaleProportionallyUpOrDown
        savedBadge.image=Self.savedBadgeImage
        savedBadge.isHidden=true
        syncBadge.image=NSImage(systemSymbolName:"arrow.triangle.2.circlepath",accessibilityDescription:"On camera")
        syncBadge.imageScaling = .scaleProportionallyUpOrDown
        syncBadge.wantsLayer=true
        syncBadge.layer?.cornerRadius=10
        syncBadge.isHidden=true
        for view in [picture,caption,dot,mark,savedBadge,syncBadge] {addSubview(view)}
        setAccessibilityElement(true);setAccessibilityRole(.button)
        refreshColors()
        themeSubscription=UITheme.observe { [weak self] in self?.refreshColors() }
    }
    required init?(coder:NSCoder) {fatalError("init(coder:) has not been implemented")}
    override func hitTest(_ point:NSPoint)->NSView? {interactive && bounds.contains(convert(point,from:superview)) ? self:nil}
    func update(_ next:FilmstripPresentationItem,height:CGFloat) {
        guard item != next || self.height != height else{return}
        if item?.id != next.id {hovering=false}
        item=next;self.height=height
        refreshColors()
        layer?.borderWidth=next.selected ? 2:0
        caption.stringValue=next.name
        dot.isHidden=next.phase == .original
        savedBadge.isHidden = !next.exported
        syncBadge.isHidden = !next.cameraOnly
        mark.isHidden=next.disposition == .unmarked
        mark.image=NSImage(systemSymbolName:next.disposition == .picked ? "heart.fill":"xmark",accessibilityDescription:nil)
        picture.alphaValue=next.disposition == .rejected ? 0.5:1
        setAccessibilityLabel(next.accessibleTitle)
        if !interactive {setAccessibilityRole(.image)}
        toolTip=interactive ? next.name+(next.exported ? " — Exported":" — Queued")+"; hover for original · P or Z to pick · X to reject · U to unmark · ⇧ click: Select range · ⌘ click: Toggle selection · Double-click: Show original in Finder · ⇧ or ⌘ double-click: Show latest saved file":nil
        if next.cameraOnly {toolTip=next.name+" — On camera. Click to import next."}
        updatePicture();needsLayout=true
    }
    private func refreshColors() {
        picture.layer?.backgroundColor=UITheme.native("viewer.background").cgColor
        syncBadge.contentTintColor=UITheme.native("text.primary")
        syncBadge.layer?.backgroundColor=UITheme.native("viewer.background").withAlphaComponent(0.8).cgColor
        mark.contentTintColor=UITheme.native("filmstrip.reviewMark")
        savedBadge.contentTintColor = .white
        let active=item?.active==true
        let selected=item?.selected==true
        layer?.backgroundColor=UITheme.native(selected ? (active ? "filmstrip.active" : "filmstrip.selected") : "filmstrip.cell").cgColor
        layer?.borderColor=UITheme.native(active ? "filmstrip.activeBorder" : "filmstrip.selectionBorder").cgColor
        caption.textColor=UITheme.native(selected ? "text.primary" : "text.secondary")
        let phase=item?.phase
        dot.layer?.backgroundColor=UITheme.native(phase == .complete ? "filmstrip.complete" :
            phase == .rendering ? "filmstrip.rendering" : "filmstrip.pending").cgColor
    }
    private static let savedBadgeImage:NSImage = {
        let image=NSImage(size:NSSize(width:20,height:20),flipped:false) { _ in
            NSColor.white.setStroke()
            let outline=NSBezierPath()
            outline.move(to:NSPoint(x:3,y:2));outline.line(to:NSPoint(x:17,y:2))
            outline.line(to:NSPoint(x:17,y:15));outline.line(to:NSPoint(x:14,y:18))
            outline.line(to:NSPoint(x:3,y:18));outline.close()
            outline.lineWidth=1.8;outline.lineJoinStyle = .round;outline.stroke()
            for rect in [NSRect(x:6,y:12,width:7,height:6),NSRect(x:6,y:2,width:8,height:7)] {
                let path=NSBezierPath(rect:rect);path.lineWidth=1.4;path.stroke()
            }
            return true
        }
        image.isTemplate=true
        return image
    }()
    private static let placeholder=NSImage(systemSymbolName:"photo.on.rectangle.angled",accessibilityDescription:nil)?.withSymbolConfiguration(.init(pointSize:28,weight:.regular))
    private func updatePicture() {
        guard let item=item else{return}
        let image=hovering ? item.original ?? item.normal:item.normal
        let next=image ?? Self.placeholder
        picture.imageScaling=image==nil ? .scaleProportionallyDown:.scaleProportionallyUpOrDown
        if picture.image !== next {picture.image=next}
    }
    override func layout() {
        super.layout()
        let width=max(1,bounds.width-8)
        picture.frame=NSRect(x:4,y:6,width:width,height:height)
        let captionY=height+10
        dot.frame=NSRect(x:6,y:captionY+5,width:7,height:7)
        caption.frame=NSRect(x:dot.isHidden ? 4:17,y:captionY,width:max(1,width-(dot.isHidden ? 0:13)),height:17)
        let preferredSize=max(9,min(16,height*0.10))
        let showsBoth = !mark.isHidden && !savedBadge.isHidden
        let size=showsBoth ? min(preferredSize,max(1,(width-16)/2)):preferredSize
        let cornerX=picture.frame.maxX-6
        let cornerY=picture.frame.maxY-6
        syncBadge.frame=NSRect(x:picture.frame.minX+4,y:picture.frame.minY+4,width:20,height:20)
        savedBadge.frame=NSRect(x:cornerX-size,y:picture.frame.minY+6,width:size,height:size)
        let markRight=cornerX
        mark.frame=NSRect(x:markRight-size,y:cornerY-size,width:size,height:size)
    }
    /// Only the carousel's stationary-pointer tracker can enable comparison.
    /// Scroll-driven tracking-area enter/exit events never change a cell.
    func setHovered(_ active:Bool) {
        guard interactive,hovering != active else{return}
        hovering=active;updatePicture()
    }
    func clearHover() {setHovered(false)}
    override func prepareForReuse() {
        super.prepareForReuse()
        hovering=false;item=nil;picture.image=nil;mark.image=nil;savedBadge.isHidden=true;syncBadge.isHidden=true
        caption.stringValue="";toolTip=nil
    }
    override func resetCursorRects() {if interactive {addCursorRect(bounds,cursor:.pointingHand)}}

    override func mouseDown(with event:NSEvent) {
        guard interactive,let item=item else{return}
        if item.cameraOnly {choose?(item.id,.replace);return}
        if event.clickCount>=2 {
            let wantsExport = !event.modifierFlags.intersection([.shift,.command]).isEmpty
            if wantsExport {
                if let url=item.exportedURL {reveal?(url)}
                else {NSSound.beep()}
            } else {reveal?(item.source)}
            return
        }
        // Single clicks retain normal macOS range and additive selection.
        let selection:FilmstripClickSelection=event.modifierFlags.contains(.shift) ? .range :
            event.modifierFlags.contains(.command) ? .toggle:.replace
        choose?(item.id,selection)
    }
    override func accessibilityPerformPress()->Bool {
        guard interactive,let item=item else{return false}
        choose?(item.id,.replace);return true
    }
}

/// Advance only by time that can actually be represented by visible frames.
/// A delayed run loop cannot consume the entire centering transition unseen.
struct FilmstripCenteringClock {
    static let duration:TimeInterval=0.34
    private var elapsed:TimeInterval=0
    private var last:TimeInterval?
    mutating func advance(now:TimeInterval)->Double {
        let delta=last.map{max(0,now-$0)} ?? (1.0/60.0)
        last=now
        elapsed+=min(1.0/30.0,delta)
        return min(1,elapsed/Self.duration)
    }
}

/// Native NSScrollView is a presentation layer. Small/medium strips keep
/// their cells mounted like the static diagnostic. Very large strips only
/// reconcile a bounded neighborhood when the viewport leaves it, never on
/// every pixel of scroll. Thumbnail demand is reported at rest.
final class NativeFilmstripView:NSScrollView {
    private let strip=NSView()
    private var themeSubscription:UITheme.Subscription?
    private var items:[FilmstripPresentationItem]=[]
    private var frames:[NSRect]=[]
    private var cells:[Int:FilmstripNativeCell]=[:]
    private var recycled:[FilmstripNativeCell]=[]
    static let retainedCellLimit=128
    private var retainsAllCells:Bool {items.count<=Self.retainedCellLimit}
    private var mountedRange:Range<Int>=0..<0
    private var lastViewportSize=NSSize.zero
    private var mountTimer:Timer?
    private var applyingSnapshot=false
    private(set) var cellReconciliationCount=0
    private var height:CGFloat=128
    private var activeID:UUID?
    private var pendingCenter=false
    private var centerAnimation:Timer?
    private var reportedMotion=false
    private var hoverTracking:NSTrackingArea?
    private weak var hoveredCell:FilmstripNativeCell?
    var hoveredPhotoID:UUID? {hoveredCell?.photoID}
    var centering:Bool {centerAnimation != nil}

    private var pending:(items:[FilmstripPresentationItem],height:CGFloat,active:UUID?)?
    private var idleTimer:Timer?
    private var lastScrollTime:TimeInterval=0
    private var observer:NSObjectProtocol?
    private(set) var scrolling=false
    private let emptyLabel=NSTextField(labelWithString:"Drop RAW or JPEG photos here")
    var onSelect:((UUID,FilmstripClickSelection)->Void)?
    var onReveal:((URL)->Void)?
    var onScrollActivity:((Bool)->Void)?
    var onPrefetch:(([UUID])->Void)?
    private var prefetched:[UUID]=[]
    var onDrop:(([URL])->Bool)?
    var onDropTargeted:((Bool)->Void)?
    var mountedCount:Int {cells.count}
    var displayedItems:[FilmstripPresentationItem] {items}

    override init(frame:NSRect) {
        super.init(frame:frame)
        drawsBackground=true;backgroundColor=UITheme.native("window.chrome")
        themeSubscription=UITheme.observe { [weak self] in
            self?.backgroundColor=UITheme.native("window.chrome")
            self?.emptyLabel.textColor=UITheme.native("text.secondary")
        }
        hasHorizontalScroller=false;hasVerticalScroller=false
        horizontalScrollElasticity = .allowed;verticalScrollElasticity = .none
        strip.wantsLayer=true
        documentView=strip
        emptyLabel.font = .systemFont(ofSize:12);emptyLabel.textColor=UITheme.native("text.secondary")
        strip.addSubview(emptyLabel)
        contentView.postsBoundsChangedNotifications=false
        observer=NotificationCenter.default.addObserver(forName:NSView.boundsDidChangeNotification,object:contentView,queue:nil){[weak self] _ in
            self?.viewportMoved()
        }
        setAccessibilityIdentifier("PhotoFilmstrip")
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder:NSCoder) {fatalError("init(coder:) has not been implemented")}
    deinit {
        centerAnimation?.invalidate();idleTimer?.invalidate();mountTimer?.invalidate()
        if let observer=observer {NotificationCenter.default.removeObserver(observer)}
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents=true
        if window==nil {cancelCentering();cancelIdleTimer();cancelMountTimer();scrolling=false;clearAllHover();reportMotion()}
    }
    override func layout() {
        super.layout()
        let size=contentSize
        if size != lastViewportSize {
            lastViewportSize=size
            updateDocumentSize()
            reconcileMounted(updateExisting:false)
            if !scrolling && !centering {publishThumbnailDemand()}
        }
        if pendingCenter,contentSize.width>0 {centerActive()}
    }
    private func updateDocumentSize() {
        let width=max(contentSize.width,(frames.last?.maxX ?? 180)+10)
        let size=NSSize(width:width,height:max(contentSize.height,height+44))
        if strip.frame.size != size {strip.setFrameSize(size)}
        emptyLabel.frame=NSRect(x:20,y:max(0,(size.height-20)/2),width:200,height:20)
    }
    func apply(_ next:[FilmstripPresentationItem],height newHeight:CGFloat,active nextActive:UUID?) {
        // During both native momentum and programmatic centering, defer
        // incoming thumbnails and aspect-ratio changes. A new selection or
        // structural change still takes effect immediately.
        if (scrolling || centering),newHeight==height,nextActive==activeID,next.count==items.count,
           zip(next,items).allSatisfy({$0.id==$1.id && $0.selected==$1.selected && $0.active==$1.active}) {
            pending=(next,newHeight,nextActive)
            return
        }
        pending=nil
        let activeMoved=nextActive.map { id in
            next.count==items.count && next.firstIndex(where:{$0.id==id}) != items.firstIndex(where:{$0.id==id})
        } ?? false
        let selectionChanged=activeID != nextActive || activeMoved
        let wasCentering=centering
        let geometryChanged=height != newHeight || next.count != items.count || zip(next,items).contains{
            $0.id != $1.id || $0.imageWidth(height:newHeight) != $1.imageWidth(height:newHeight)
        }
        guard next != items || geometryChanged || selectionChanged else{return}
        // Thumbnail aspect ratios may become known asynchronously. Keep
        // the same leading visible photo and offset when they do.
        let oldOrigin=contentView.bounds.minX
        let leading=geometryChanged ? frames.firstIndex(where:{$0.maxX>=oldOrigin}).map{(items[$0].id,oldOrigin-frames[$0].minX)}:nil
        applyingSnapshot=true
        items=next;height=newHeight;activeID=nextActive
        contentView.postsBoundsChangedNotifications = !retainsAllCells
        if geometryChanged {
            cancelCentering();cancelMountTimer();clearAllHover()
            var x:CGFloat=10
            frames=items.map {item in
                let width=item.imageWidth(height:height)+8
                defer{x+=width+8}
                return NSRect(x:x,y:8,width:width,height:height+28)
            }
            updateDocumentSize()
            if !selectionChanged,let (id,offset)=leading,let i=items.firstIndex(where:{$0.id==id}) {
                let x=max(0,min(strip.bounds.width-contentSize.width,frames[i].minX+offset))
                contentView.scroll(to:NSPoint(x:x,y:0));reflectScrolledClipView(contentView)
            }
        }
        emptyLabel.isHidden = !items.isEmpty
        reconcileMounted(updateExisting:true)
        applyingSnapshot=false
        if selectionChanged || (geometryChanged && wasCentering) {centerActive()}
        else if !scrolling && !centering {publishThumbnailDemand()}
    }
    private func scrollOrigin(_ x:CGFloat) {
        contentView.scroll(to:NSPoint(x:x,y:0));reflectScrolledClipView(contentView)
        // The native clip view alone moves the retained cells. Large strips
        // schedule a structural pass only when their coverage runs out.
        viewportMoved()
    }
    private func cancelCentering() {
        centerAnimation?.invalidate();centerAnimation=nil
    }
    private func reportMotion() {
        let moving=scrolling || centering
        guard moving != reportedMotion else{return}
        reportedMotion=moving;onScrollActivity?(moving)
    }
    private func centerActive() {
        pendingCenter=contentSize.width<=0
        guard !pendingCenter,let id=activeID,let index=items.firstIndex(where:{$0.id==id}) else {
            cancelCentering();reportMotion();return
        }
        cancelCentering()
        // Explicit selection takes precedence over residual trackpad
        // momentum, but a new deliberate swipe can still interrupt it.
        cancelIdleTimer();scrolling=false
        clearAllHover()
        let target=max(0,min(strip.bounds.width-contentSize.width,frames[index].midX-contentSize.width/2))
        let start=contentView.bounds.minX
        guard abs(target-start)>1,!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,window != nil else {
            scrollOrigin(target);finishViewport();reportMotion();return
        }
        // Selection can temporarily occupy the main run loop (loading the
        // next image, rebuilding SwiftUI, or updating thumbnails). Starting
        // from wall-clock time here used to allow the first timer callback to
        // jump directly to the target. Start on the first delivered tick and
        // cap elapsed time per tick so there are always visible positions.
        var clock=FilmstripCenteringClock()
        let timer=Timer(timeInterval:1.0/60.0,repeats:true){[weak self] timer in
            guard let self=self else{timer.invalidate();return}
            let t=clock.advance(now:ProcessInfo.processInfo.systemUptime)
            let ease=CGFloat(t*t*(3-2*t))
            self.scrollOrigin(start+(target-start)*ease)
            if t>=1 {self.finishCentering()}
        }
        centerAnimation=timer
        reportMotion()
        RunLoop.main.add(timer,forMode:.common)
        RunLoop.main.add(timer,forMode:.eventTracking)
    }
    private func finishCentering() {
        cancelCentering()
        if let next=pending {
            pending=nil;apply(next.items,height:next.height,active:next.active)
            // Newly received aspect ratios can move the intended center.
            // Correct from the visible position, never snap to it.
            centerActive()
        } else {finishViewport();reportMotion()}
    }
    override func updateTrackingAreas() {
        if let tracking=hoverTracking {removeTrackingArea(tracking)}
        let tracking=NSTrackingArea(rect:.zero,options:[.mouseMoved,.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect],owner:self,userInfo:nil)
        hoverTracking=tracking;addTrackingArea(tracking)
        super.updateTrackingAreas()
    }
    override func mouseMoved(with event:NSEvent) {updateHover(at:event.locationInWindow)}
    override func mouseExited(with event:NSEvent) {clearAllHover()}
    /// An unmoving pointer must never compare a newly scrolled-under photo.
    /// A fresh physical mouseMoved event explicitly selects the one cell.
    func updateHover(at point:NSPoint) {
        guard !scrolling,!centering,contentView.visibleRect.intersection(contentView.bounds).contains(contentView.convert(point,from:nil)) else {clearAllHover();return}
        let local=strip.convert(point,from:nil)
        let range=indexRange(in:NSRect(x:local.x,y:local.y,width:1,height:1))
        let next=range.first.flatMap{cells[$0]}.flatMap{cell in
            cell.visibleRect.intersection(cell.bounds).contains(cell.convert(point,from:nil)) ? cell:nil
        }
        if hoveredCell !== next {
            hoveredCell?.clearHover()
            hoveredCell=next
        }
        next?.setHovered(true)
    }
    private func clearAllHover() {
        hoveredCell?.clearHover();hoveredCell=nil
    }
    /// Two binary searches; no array construction, sorting or model callbacks
    /// are needed on a moving clip origin.
    private func indexRange(in rect:NSRect)->Range<Int> {
        var low=0,high=frames.count
        while low<high {
            let mid=(low+high)/2
            if frames[mid].maxX<rect.minX {low=mid+1}else{high=mid}
        }
        let first=low
        high=frames.count
        while low<high {
            let mid=(low+high)/2
            if frames[mid].minX<=rect.maxX {low=mid+1}else{high=mid}
        }
        return first..<max(first,low)
    }
    private func cancelMountTimer() {mountTimer?.invalidate();mountTimer=nil}
    private func viewportMoved() {
        guard !applyingSnapshot,!retainsAllCells,!frames.isEmpty else{return}
        let visible=indexRange(in:contentView.bounds)
        guard visible.lowerBound<mountedRange.lowerBound || visible.upperBound>mountedRange.upperBound else{return}
        // AppKit scrolling wins the event. Let the next run-loop frame mount
        // placeholders/cells if we crossed the previous neighborhood; no
        // reconfiguration of existing cells or prefetch during motion.
        guard mountTimer==nil else{return}
        let timer=Timer(timeInterval:0.025,repeats:false){[weak self] _ in
            guard let self=self else{return}
            self.mountTimer=nil
            self.reconcileMounted(updateExisting:false)
            if !self.scrolling && !self.centering {self.publishThumbnailDemand()}
        }
        mountTimer=timer;RunLoop.main.add(timer,forMode:.common)
    }
    private func reconcileMounted(updateExisting:Bool) {
        let range=retainsAllCells ? 0..<frames.count:indexRange(in:contentView.bounds.insetBy(dx:-320,dy:0))
        guard updateExisting || range != mountedRange else{return}
        cellReconciliationCount+=1
        for index in Array(cells.keys) where !range.contains(index) {
            if let cell=cells.removeValue(forKey:index) {
                if hoveredCell===cell {clearAllHover()}
                cell.prepareForReuse();cell.removeFromSuperview();recycled.append(cell)
            }
        }
        for index in range {
            if let cell=cells[index] {
                guard updateExisting else{continue}
                if cell.frame != frames[index] {cell.frame=frames[index]}
                cell.update(items[index],height:height)
            } else {
                let cell=recycled.popLast() ?? FilmstripNativeCell(frame:.zero)
                cell.choose={[weak self] id,selection in
                    guard let self=self else{return}
                    if self.activeID==id,selection == .replace {self.centerActive()}
                    self.onSelect?(id,selection)
                }
                cell.reveal={[weak self] url in self?.onReveal?(url)}
                cells[index]=cell
                cell.frame=frames[index];cell.update(items[index],height:height)
                strip.addSubview(cell)
            }
        }
        mountedRange=range
        if recycled.count>24 {recycled.removeFirst(recycled.count-24)}
    }
    private func publishThumbnailDemand() {
        // The worker needs only currently visible photos plus a small margin.
        // A newly visible photo may briefly be a placeholder, but the
        // scroll/momentum event never incurs model or thumbnail queue work.
        let visible=contentView.bounds
        let range=indexRange(in:visible.insetBy(dx:-min(240,visible.width*0.2),dy:0))
        let midpoint=visible.midX
        let ids=range.sorted{abs(frames[$0].midX-midpoint)<abs(frames[$1].midX-midpoint)}.map{items[$0].id}
        if ids != prefetched {prefetched=ids;onPrefetch?(ids)}
    }
    private func finishViewport() {
        cancelMountTimer()
        reconcileMounted(updateExisting:false)
        publishThumbnailDemand()
    }
    private func cancelIdleTimer() {idleTimer?.invalidate();idleTimer=nil}
    func beginScrolling() {
        if centering {cancelCentering()}
        lastScrollTime=ProcessInfo.processInfo.systemUptime
        if !scrolling {
            scrolling=true;clearAllHover();reportMotion()
        }
        // One inexpensive idle clock per gesture, not a cancelled/allocated
        // Timer for every trackpad packet.
        guard idleTimer==nil else{return}
        let timer=Timer(timeInterval:0.08,repeats:true){[weak self] _ in
            guard let self=self else{return}
            if ProcessInfo.processInfo.systemUptime-self.lastScrollTime>=0.16 {self.endScrolling()}
        }
        idleTimer=timer;RunLoop.main.add(timer,forMode:.common)
    }
    func endScrolling() {
        cancelIdleTimer()
        guard scrolling else{return}
        scrolling=false
        if let next=pending {pending=nil;apply(next.items,height:next.height,active:next.active)}
        clearAllHover()
        finishViewport()
        reportMotion()
    }
    private func dropURLs(_ sender:NSDraggingInfo)->[URL] {
        (sender.draggingPasteboard.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) ?? []).compactMap{$0 as? URL}
    }
    override func draggingEntered(_ sender:NSDraggingInfo)->NSDragOperation {
        let accepted = !dropURLs(sender).isEmpty
        onDropTargeted?(accepted)
        return accepted ? .copy:[]
    }
    override func draggingExited(_ sender:NSDraggingInfo?) {onDropTargeted?(false)}
    override func prepareForDragOperation(_ sender:NSDraggingInfo)->Bool {!dropURLs(sender).isEmpty}
    override func performDragOperation(_ sender:NSDraggingInfo)->Bool {
        onDropTargeted?(false)
        return onDrop?(dropURLs(sender)) ?? false
    }
    override func scrollWheel(with event:NSEvent) {
        if centering && (event.momentumPhase != [] || (event.scrollingDeltaX==0 && event.scrollingDeltaY==0)) {return}
        beginScrolling()
        super.scrollWheel(with:event)
        // The idle clock also handles momentum end, keeping its packet
        // free of thumbnail reconciliation and model updates.
    }
}

/// Diagnostic only: the same native cells mounted *once*, with immutable
/// images and geometry. Plain AppKit scrolling, no bounds observers,
/// view recycling, prefetch, hover tracking, timers or model callbacks.
final class StaticFilmstripScrollView:NSScrollView {
    private let strip=NSView()
    private var themeSubscription:UITheme.Subscription?
    let snapshot:[FilmstripPresentationItem]
    var mountedCount:Int {strip.subviews.count}
    init(frame:NSRect,items:[FilmstripPresentationItem],height:CGFloat) {
        snapshot=items
        super.init(frame:frame)
        drawsBackground=true;backgroundColor=UITheme.native("window.chrome")
        themeSubscription=UITheme.observe { [weak self] in self?.backgroundColor=UITheme.native("window.chrome") }
        hasHorizontalScroller=false;hasVerticalScroller=false
        horizontalScrollElasticity = .allowed;verticalScrollElasticity = .none
        contentView.postsBoundsChangedNotifications=false
        strip.wantsLayer=true
        var x:CGFloat=10
        for item in items {
            let width=item.imageWidth(height:height)+8
            let cell=FilmstripNativeCell(frame:NSRect(x:x,y:8,width:width,height:height+28))
            cell.interactive=false
            cell.update(item,height:height)
            strip.addSubview(cell)
            x+=width+8
        }
        strip.setFrameSize(NSSize(width:max(frame.width,x+2),height:height+44))
        documentView=strip
        setAccessibilityIdentifier("StaticPhotoFilmstrip")
    }
    required init?(coder:NSCoder) {fatalError("init(coder:) has not been implemented")}
}

/// A native window, intentionally not a SwiftUI scene. The editor's global
/// keyboard/gesture monitors recognize it and leave its events untouched.
final class StaticCarouselWindow:NSWindow,NSWindowDelegate {
    var onFocusChange:((Bool)->Void)?
    var onClose:(()->Void)?
    private(set) var closed=false
    private let thumbnailHeight:CGFloat
    private var themeSubscription:UITheme.Subscription?
    init(width:CGFloat,thumbnailHeight:CGFloat) {
        self.thumbnailHeight=thumbnailHeight
        super.init(contentRect:NSRect(x:0,y:0,width:width,height:thumbnailHeight+80),
            styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        isReleasedWhenClosed=false
        title="Static Carousel — Scrolling Test"
        minSize=NSSize(width:440,height:thumbnailHeight+80)
        delegate=self
        let label=NSTextField(labelWithString:"Preparing a frozen thumbnail snapshot…")
        label.alignment = .center;label.font = .systemFont(ofSize:13)
        let loading=NSView(frame:contentLayoutRect)
        label.frame=loading.bounds;label.autoresizingMask=[.width,.height]
        loading.addSubview(label);contentView=loading
        themeMessage(label,in:loading)
        center()
    }
    func install(items:[FilmstripPresentationItem],total:Int) {
        guard !closed else{return}
        let root=NSView(frame:contentLayoutRect)
        let scroll=StaticFilmstripScrollView(frame:NSRect(x:0,y:0,width:root.bounds.width,height:thumbnailHeight+44),
            items:items,height:thumbnailHeight)
        scroll.autoresizingMask=[.width]
        let missing=items.filter{$0.normal==nil}.count
        let partial=items.count<total ? " of \(total)":""
        let unavailable=missing>0 ? " · \(missing) thumbnails unavailable":""
        let message=NSTextField(labelWithString:"\(items.count)\(partial) photos · Frozen AppKit cells · Scroll horizontally\(unavailable)")
        message.alignment = .center;message.font = .systemFont(ofSize:12)
        message.lineBreakMode = .byTruncatingTail
        message.frame=NSRect(x:8,y:thumbnailHeight+51,width:max(0,root.bounds.width-16),height:18)
        message.autoresizingMask=[.width,.minYMargin]
        root.addSubview(scroll);root.addSubview(message)
        contentView=root
        themeMessage(message,in:root)
    }
    private func themeMessage(_ label:NSTextField,in view:NSView) {
        func apply(_ label:NSTextField?, _ view:NSView?) {
            label?.textColor=UITheme.native("text.secondary")
            view?.layer?.backgroundColor=UITheme.native("window.chrome").cgColor
        }
        view.wantsLayer=true
        apply(label,view)
        themeSubscription=UITheme.observe { [weak label,weak view] in apply(label,view) }
    }
    func windowDidBecomeKey(_ notification:Notification) {onFocusChange?(true)}
    func windowDidResignKey(_ notification:Notification) {onFocusChange?(false)}
    func windowWillClose(_ notification:Notification) {
        closed=true;onFocusChange?(false);onClose?()
    }
    static func owns(_ event:NSEvent)->Bool {(event.window ?? NSApp.keyWindow) is StaticCarouselWindow}
}

/// Native presentation bridge. No ObservableObject notification or SwiftUI
/// reconciliation is needed for a thumbnail decode or status change.
final class FilmstripPresentationStore {
    private(set) var items:[FilmstripPresentationItem]=[]
    private(set) var activeID:UUID?
    private weak var view:NativeFilmstripView?
    private var height:CGFloat=128
    func publish(_ next:[FilmstripPresentationItem],active nextActive:UUID?) {
        guard next != items || nextActive != activeID else{return}
        items=next;activeID=nextActive
        view?.apply(next,height:height,active:nextActive)
    }
    func attach(_ view:NativeFilmstripView,height:CGFloat) {
        self.view=view;self.height=height
        view.apply(items,height:height,active:activeID)
    }
}
struct NativeFilmstrip: NSViewRepresentable,Equatable {
    let store:FilmstripPresentationStore
    let height:CGFloat
    let onSelect:(UUID,FilmstripClickSelection)->Void
    let onScrollActivity:(Bool)->Void
    let onPrefetch:([UUID])->Void
    let onDrop:([URL])->Bool
    let onDropTargeted:(Bool)->Void
    let regions:SliderHitRegions
    static func ==(a:Self,b:Self)->Bool {a.height==b.height && a.store===b.store}
    func makeNSView(context:Context)->NativeFilmstripView {
        let view=NativeFilmstripView(frame:.zero)
        view.onSelect=onSelect
        view.onReveal={url in
            guard FileManager.default.fileExists(atPath:url.path) else{NSSound.beep();return}
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        view.onScrollActivity=onScrollActivity;view.onPrefetch=onPrefetch
        view.onDrop=onDrop;view.onDropTargeted=onDropTargeted
        regions.register("Filmstrip",view:view)
        store.attach(view,height:height)
        return view
    }
    func updateNSView(_ view:NativeFilmstripView,context:Context) {
        view.onSelect=onSelect;view.onScrollActivity=onScrollActivity;view.onPrefetch=onPrefetch
        view.onDrop=onDrop;view.onDropTargeted=onDropTargeted
        regions.register("Filmstrip",view:view)
        store.attach(view,height:height)
    }
    static func dismantleNSView(_ view:NativeFilmstripView,coordinator:()) {view.endScrolling()}
}
