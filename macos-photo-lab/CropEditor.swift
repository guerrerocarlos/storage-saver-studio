import AppKit
import SwiftUI
import QuartzCore

private struct PointingCursorModifier:ViewModifier {
    @Environment(\.isEnabled) private var enabled
    var allowed:Bool
    func body(content:Content)->some View {
        content.onHover { hovered in
            if hovered && enabled && allowed {NSCursor.pointingHand.set()}
            else if !hovered {NSCursor.arrow.set()}
        }
    }
}
extension View {
    func pointingCursor(allowed:Bool=true)->some View {modifier(PointingCursorModifier(allowed:allowed))}
}


/// Pointer-held comparison control. Gesture state resets on release or
/// cancellation even when the pointer leaves the button.
struct EyeHoldButton:View {
    let enabled:Bool
    let onHold:(Bool)->Void
    @GestureState private var pressed=false
    var body:some View {
        Image(systemName:pressed ? "eye.fill":"eye")
            .font(.system(size:14,weight:.medium))
            .frame(width:32,height:28)
            .background(UITheme.color("overlay.ink").opacity(pressed ? 0.21:0.06),in:Capsule())
            .opacity(enabled ? 1:0.35)
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance:0).updating($pressed){_,state,_ in state=true})
            .allowsHitTesting(enabled).pointingCursor(allowed:enabled)
            .onChange(of:pressed){_,value in onHold(value && enabled)}
            .onChange(of:enabled){_,value in if !value {onHold(false)}}
            .onDisappear{onHold(false)}
            .help("Hold to see original RAW (Space)")
            .accessibilityLabel("Compare original RAW")
            .accessibilityHint("Hold the button, or hold Space")
            .accessibilityAddTraits(.isButton)
    }
}

/// The main window owns this reference without observing its changes.
/// Only the crop controls observe committed geometry; independent numeric
/// readouts observe the throttled live geometry.
final class CropLiveDraft:ObservableObject {
    @Published private(set) var crop:CropSettings?
    func update(_ value:CropSettings?) {
        if value != crop {crop=value}
    }
}
final class CropDraftSession:ObservableObject {
    @Published private(set) var draft:CropSettings?
    let live=CropLiveDraft()
    weak var canvas:NativeCropCanvas?
    var currentCrop:CropSettings? {canvas?.isDragging==true ? canvas?.currentCrop:draft}
    func commit(_ value:CropSettings?) {
        if value != draft {draft=value}
        live.update(value)
    }
    func clear() {canvas=nil;commit(nil)}
}
struct CropLiveReader<Content:View>:View {
    @ObservedObject var live:CropLiveDraft
    @ViewBuilder let content:(CropSettings?)->Content
    var body:some View {content(live.crop)}
}
struct CropCommittedReader<Content:View>:View {
    @ObservedObject var session:CropDraftSession
    @ViewBuilder let content:(CropSettings?)->Content
    var body:some View {content(session.draft)}
}
enum CropKeyCommands {
    static func isApply(keyCode:UInt16,modifiers:NSEvent.ModifierFlags,editingText:Bool)->Bool {
        !editingText && (keyCode==36 || keyCode==76) && modifiers.intersection([.command,.shift,.option,.control]).isEmpty
    }
}

struct CropEditorView:View {
    let image:NSImage
    let sourceSize:CGSize
    let session:CropDraftSession
    let outputDimensions:(CropSettings)->(Int,Int)
    @Binding var crop:CropSettings
    let onApply:()->Void
    let onCancel:()->Void
    @State private var aspect:Aspect = .current
    @State private var grid=true
    @State private var rotating=false

    enum Aspect:String,CaseIterable,Identifiable {
        case current="Current",original="Original",square="1:1",threeTwo="3:2",fourThree="4:3",sixteenNine="16:9",twoThree="2:3",threeFour="3:4",nineSixteen="9:16"
        var id:Self {self}
        func ratio(original:Double)->Double? {
            switch self {
            case .current:return nil
            case .original:return original
            case .square:return 1
            case .threeTwo:return 3.0/2
            case .fourThree:return 4.0/3
            case .sixteenNine:return 16.0/9
            case .twoThree:return 2.0/3
            case .threeFour:return 3.0/4
            case .nineSixteen:return 9.0/16
            }
        }
    }

    private var orientedSize:CGSize {crop.orientedSize(width:sourceSize.width,height:sourceSize.height)}
    private var normalizedAspect:Double? {
        let ratio=orientedSize.width/max(1,orientedSize.height)
        return aspect.ratio(original:ratio).map{$0/ratio}
    }
    private func rotate(_ direction:Int) {
        crop.rotateQuarter(direction);aspect = .current
    }
    private var controls:some View {
        ViewThatFits(in:.horizontal) {
            HStack(spacing:12) {aspectControls;straightenControls;Spacer(minLength:4);actionControls}
            VStack(spacing:7) {
                HStack{aspectControls;Spacer();actionControls}
                HStack{straightenControls;Spacer()}
            }
        }
        .padding(8)
        .background(UITheme.color("window.chrome"),in:RoundedRectangle(cornerRadius:7))
    }
    private var aspectControls:some View {
        HStack(spacing:5) {
            Picker("Aspect",selection:$aspect) {
                ForEach(Aspect.allCases){choice in Text(choice.rawValue).tag(choice)}
            }.labelsHidden().frame(width:92).focusEffectDisabled().pointingCursor()
             .help("Crop aspect ratio")
            Button {rotate(-1)} label:{Image(systemName:"rotate.left")}.pointingCursor().help("Rotate 90° left")
            Button {rotate(1)} label:{Image(systemName:"rotate.right")}.pointingCursor().help("Rotate 90° right")
        }.controlSize(.small).focusEffectDisabled().fixedSize()
    }
    private var straightenControls:some View {
        HStack(spacing:6) {
            Text("Straighten").font(.caption)
            Slider(value:$crop.angle,in:-45...45,onEditingChanged:{rotating=$0})
                .frame(width:145).focusEffectDisabled().pointingCursor()
                .accessibilityLabel("Straighten angle")
                .help("Rotate the crop by up to 45 degrees to level a horizon. The crop scales to avoid blank corners; the original file is unchanged.")
            CropLiveReader(live:session.live) {live in
                Text(String(format:"%+.1f°",live?.angle ?? crop.angle)).font(.caption.monospacedDigit()).frame(width:52,alignment:.trailing)
            }
            Toggle("Grid",isOn:$grid).toggleStyle(.switch).controlSize(.small).focusEffectDisabled().pointingCursor()
        }.fixedSize()
    }
    private var actionControls:some View {
        HStack(spacing:5) {
            Button("Swap Orientation") {
                crop.swapOrientation(imageSize:orientedSize)
                aspect = .current
            }.pointingCursor().help("Swap the crop between portrait and landscape without rotating the photo.")
            Button("Reset"){crop = .identity;aspect = .current}.pointingCursor()
            Button("Cancel",action:onCancel).pointingCursor()
            Button("Apply",action:onApply).buttonStyle(.borderedProminent).pointingCursor()
        }.controlSize(.small).focusEffectDisabled().fixedSize()
    }
    var body:some View {
        VStack(spacing:8) {
            controls
            GeometryReader {geo in
                let canvas=geo.size
                CropCanvas(image:image,sourceSize:sourceSize,canvas:canvas,crop:$crop,session:session,
                           grid:grid,rotating:rotating,onFreeResize:{aspect = .current})
                    .frame(width:canvas.width,height:canvas.height)
            }
            CropLiveReader(live:session.live) {live in
                let value=live ?? crop
                let (w,h)=value.nativeDimensions(width:Int(sourceSize.width),height:Int(sourceSize.height))
                let output=outputDimensions(value)
                Text("Drag black margin to rotate · ⇧ change aspect · ↩ apply · Crop \(w) × \(h) · Output \(output.0) × \(output.1)")
                    .font(.caption2).foregroundStyle(UITheme.color("text.secondary")).lineLimit(1).minimumScaleFactor(0.65)
            }
        }
        .onChange(of:aspect){_,_ in if let ratio=normalizedAspect {crop.constrain(aspect:ratio)}}
    }
}

/// SwiftUI hosts the crop canvas, but pointer tracking and overlay drawing
/// stay in AppKit. Updating a crop rectangle never rebuilds the photo layer.
private struct CropCanvas:NSViewRepresentable {
    let image:NSImage
    let sourceSize:CGSize
    let canvas:CGSize
    @Binding var crop:CropSettings
    let session:CropDraftSession
    let grid:Bool
    let rotating:Bool
    let onFreeResize:()->Void

    func makeNSView(context:Context)->NativeCropCanvas {
        NativeCropCanvas(frame:CGRect(origin:.zero,size:canvas))
    }
    func updateNSView(_ view:NativeCropCanvas,context:Context) {
        let binding=$crop
        session.canvas=view
        view.onCropChange={binding.wrappedValue=$0}
        view.onLiveCropChange={ [weak session] in session?.live.update($0)}
        view.onFreeResize=onFreeResize
        view.configure(image:image,sourceSize:sourceSize,crop:crop,grid:grid,rotating:rotating)
    }
}

/// A cached photo layer plus lightweight vector guide layers. Mouse events
/// update the guides immediately; isolated dimensions are coalesced to 15 Hz
/// and the actual editor draft is committed only on mouse-up.
final class NativeCropCanvas:NSView {
    static let publicationInterval=1.0/15.0
    private let photoViewport=CALayer()
    private let photoLayer=CALayer()
    private(set) var imageFrame=CGRect.zero
    // Solid, reusable rect layers are composited by Core Animation without
    // tessellating or rasterizing a large mask/path on every pointer event.
    private let shadeLayers=(0..<4).map{_ in CALayer()}
    private let gridLayers=(0..<16).map{_ in CALayer()}
    private let borderLayers=(0..<4).map{_ in CALayer()}
    private let handleLayers=(0..<8).map{_ in CALayer()}
    private var photo:NSImage?
    private var sourceSize=CGSize.zero
    private var grid=true,rotating=false
    private var geometrySize=CGSize.zero
    private var transformCrop=CropSettings.identity
    private(set) var currentCrop=CropSettings.identity
    private var publishedCrop=CropSettings.identity
    var onCropChange:((CropSettings)->Void)?
    var onLiveCropChange:((CropSettings)->Void)?
    var onFreeResize:(()->Void)?
    private struct DragState {
        var rect:CGRect
        var handle:CropHandle
        var start:CGPoint
        var last:CGPoint
        var shiftHeld:Bool
        var rotation:CropRotationDrag?
    }
    private var drag:DragState?
    private var tracking:NSTrackingArea?
    private var isRotatingDrag:Bool {drag?.rotation != nil}
    var isDragging:Bool {drag != nil}
    private var didMove=false
    private var themeSubscription:UITheme.Subscription?
    private lazy var rotationCursor = Self.makeRotationCursor()
    private var freeResizePending=false
    private var lastPublication=0.0
    private var pendingPublication:DispatchWorkItem?
    override var isFlipped:Bool {true}
    override var mouseDownCanMoveWindow:Bool {false}
    override var acceptsFirstResponder:Bool {true}
    override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}

    override init(frame:NSRect) {
        super.init(frame:frame)
        wantsLayer=true
        guard let root=layer else{return}
        root.masksToBounds=true
        root.isGeometryFlipped=true
        photoViewport.masksToBounds=true
        photoViewport.isGeometryFlipped=true
        photoViewport.addSublayer(photoLayer)
        photoLayer.contentsGravity = .resize
        photoLayer.minificationFilter = .linear
        photoLayer.magnificationFilter = .linear
        handleLayers.forEach { $0.borderWidth=1; $0.cornerRadius=2 }
        refreshColors()
        themeSubscription=UITheme.observe { [weak self] in
            self?.refreshColors()
            self?.rotationCursor=Self.makeRotationCursor()
        }
        ([photoViewport]+shadeLayers+gridLayers+borderLayers+handleLayers).forEach{root.addSublayer($0)}
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Crop image")
        setAccessibilityHelp("Drag handles to resize. Hold Shift to change aspect ratio. Drag inside to move, the shaded image to draw a new crop, or the black margin to rotate.")
    }
    required init?(coder:NSCoder){fatalError("init(coder:) has not been implemented")}

    private func refreshColors() {
        withoutAnimation {
            layer?.backgroundColor=UITheme.native("viewer.background").cgColor
            shadeLayers.forEach { $0.backgroundColor=UITheme.native("crop.shade").withAlphaComponent(0.55).cgColor }
            gridLayers.forEach { $0.backgroundColor=UITheme.native("crop.grid").withAlphaComponent(0.65).cgColor }
            borderLayers.forEach { $0.backgroundColor=UITheme.native("crop.border").cgColor }
            handleLayers.forEach {
                $0.backgroundColor=UITheme.native("crop.handle").cgColor
                $0.borderColor=UITheme.native("crop.handleBorder").withAlphaComponent(0.65).cgColor
            }
        }
    }

    private func withoutAnimation(_ changes:()->Void) {
        CATransaction.begin();CATransaction.setDisableActions(true)
        changes()
        CATransaction.commit()
    }
    func configure(image:NSImage,sourceSize:CGSize,crop:CropSettings,grid:Bool,rotating:Bool) {
        let photoChanged=photo !== image
        let sourceChanged=self.sourceSize != sourceSize
        let guideStyleChanged=self.grid != grid || self.rotating != rotating
        let sizeChanged=geometrySize != bounds.size
        self.sourceSize=sourceSize;self.grid=grid;self.rotating=rotating
        let old=currentCrop
        // SwiftUI can acknowledge a throttled intermediate value while the
        // native pointer is already further along. Never rewind its drag.
        if drag==nil {currentCrop=crop.sanitized;publishedCrop=currentCrop}
        if photoChanged {
            photo=image
            withoutAnimation {photoLayer.contents=image.cgImage(forProposedRect:nil,context:nil,hints:nil)}
        }
        let transformChanged=sourceChanged || transformCrop.angle != currentCrop.angle || transformCrop.quarterTurns != currentCrop.quarterTurns
        if photoChanged || transformChanged || sizeChanged {updatePhotoGeometry()}
        if old != currentCrop || guideStyleChanged || sizeChanged || photoChanged || sourceChanged {updateGuides()}
    }
    override func layout() {
        super.layout()
        if geometrySize != bounds.size {updatePhotoGeometry();updateGuides()}
    }
    private func updatePhotoGeometry() {
        geometrySize=bounds.size;transformCrop=currentCrop
        let odd=currentCrop.quarterTurns%2 != 0
        let oriented=currentCrop.orientedSize(width:sourceSize.width,height:sourceSize.height)
        imageFrame=CropCanvasLayout.imageFrame(in:bounds,orientedSize:oriented)
        let scale=currentCrop.coverScale(width:sourceSize.width,height:sourceSize.height)
        withoutAnimation {
            photoViewport.frame=imageFrame
            photoLayer.bounds=CGRect(x:0,y:0,width:odd ? imageFrame.height:imageFrame.width,height:odd ? imageFrame.width:imageFrame.height)
            photoLayer.position=CGPoint(x:imageFrame.width/2,y:imageFrame.height/2)
            // Saved crop angles are clockwise in top-left pixel coordinates.
            // The photo layer's affine rotation uses the opposite sign.
            let layerAngle = -currentCrop.totalAngle * Double.pi / 180
            photoLayer.setAffineTransform(CGAffineTransform(rotationAngle:layerAngle).scaledBy(x:scale,y:scale))
        }
    }
    private func updateGuides() {
        let rect=currentCrop.rect
        let f=imageFrame
        let r=CGRect(x:f.minX+rect.minX*f.width,y:f.minY+rect.minY*f.height,width:rect.width*f.width,height:rect.height*f.height)
        let shadeFrames=[
            CGRect(x:f.minX,y:f.minY,width:f.width,height:max(0,r.minY-f.minY)),
            CGRect(x:f.minX,y:r.maxY,width:f.width,height:max(0,f.maxY-r.maxY)),
            CGRect(x:f.minX,y:r.minY,width:max(0,r.minX-f.minX),height:r.height),
            CGRect(x:r.maxX,y:r.minY,width:max(0,f.maxX-r.maxX),height:r.height)
        ]
        let borderFrames=[
            CGRect(x:r.minX,y:r.minY-0.5,width:r.width,height:1),
            CGRect(x:r.minX,y:r.maxY-0.5,width:r.width,height:1),
            CGRect(x:r.minX-0.5,y:r.minY,width:1,height:r.height),
            CGRect(x:r.maxX-0.5,y:r.minY,width:1,height:r.height)
        ]
        let points=[CGPoint(x:r.minX,y:r.minY),CGPoint(x:r.midX,y:r.minY),CGPoint(x:r.maxX,y:r.minY),
                    CGPoint(x:r.minX,y:r.midY),CGPoint(x:r.maxX,y:r.midY),
                    CGPoint(x:r.minX,y:r.maxY),CGPoint(x:r.midX,y:r.maxY),CGPoint(x:r.maxX,y:r.maxY)]
        let half=CropHandleLayout.size/2
        let count=(rotating || isRotatingDrag) ? 9:3
        withoutAnimation {
            for i in shadeLayers.indices {shadeLayers[i].frame=shadeFrames[i]}
            for i in borderLayers.indices {borderLayers[i].frame=borderFrames[i]}
            for i in gridLayers.indices {
                let line=gridLayers[i],visible=grid && i<2*(count-1)
                if line.isHidden==visible {line.isHidden = !visible}
                guard visible else{continue}
                let fraction=Double(i/2+1)/Double(count)
                if i%2==0 {
                    line.frame=CGRect(x:r.minX+r.width*fraction-0.35,y:r.minY,width:0.7,height:r.height)
                } else {
                    line.frame=CGRect(x:r.minX,y:r.minY+r.height*fraction-0.35,width:r.width,height:0.7)
                }
            }
            for i in handleLayers.indices {
                let p=points[i]
                let x=min(max(f.minX+half,p.x),max(f.minX+half,f.maxX-half))
                let y=min(max(f.minY+half,p.y),max(f.minY+half,f.maxY-half))
                handleLayers[i].frame=CGRect(x:x-half,y:y-half,width:CropHandleLayout.size,height:CropHandleLayout.size)
            }
        }
    }
    private func normalized(_ p:CGPoint)->CGPoint {CropCanvasLayout.normalized(p,in:imageFrame)}
    private func point(_ event:NSEvent)->CGPoint {normalized(convert(event.locationInWindow,from:nil))}
    private static func makeRotationCursor()->NSCursor {
        let icon=NSImage(size:NSSize(width:24,height:24),flipped:false){_ in
            let path=NSBezierPath()
            path.appendArc(withCenter:NSPoint(x:12,y:12),radius:7,startAngle:45,endAngle:315,clockwise:false)
            path.move(to:NSPoint(x:11,y:7));path.line(to:NSPoint(x:17,y:7));path.line(to:NSPoint(x:17,y:1))
            path.lineCapStyle = .round;path.lineJoinStyle = .round
            UITheme.native("overlay.shade").setStroke();path.lineWidth=4;path.stroke()
            UITheme.native("overlay.ink").setStroke();path.lineWidth=2;path.stroke()
            return true
        }
        return NSCursor(image:icon,hotSpot:NSPoint(x:12,y:12))
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {removeTrackingArea(tracking)}
        let area=NSTrackingArea(rect:.zero,options:[.inVisibleRect,.activeInKeyWindow,.mouseMoved,.mouseEnteredAndExited],owner:self,userInfo:nil)
        addTrackingArea(area);tracking=area
    }
    private func updateCursor(_ p:CGPoint) {
        let target:CropDragTarget
        if let drag {
            target=drag.rotation == nil ? .crop(drag.handle):.rotate
        } else {
            target=CropDragTarget.hit(p,rect:currentCrop.rect,imageSize:imageFrame.size)
        }
        let position:NSCursor.FrameResizePosition
        switch target {
        case .rotate: rotationCursor.set();return
        case .crop(.move),.crop(.new): NSCursor.arrow.set();return
        case .crop(.topLeft): position = .topLeft
        case .crop(.top): position = .top
        case .crop(.topRight): position = .topRight
        case .crop(.left): position = .left
        case .crop(.right): position = .right
        case .crop(.bottomLeft): position = .bottomLeft
        case .crop(.bottom): position = .bottom
        case .crop(.bottomRight): position = .bottomRight
        }
        NSCursor.frameResize(position:position,directions:.all).set()
    }
    override func mouseEntered(with event:NSEvent) {if !isDragging {updateCursor(point(event))}}
    override func mouseMoved(with event:NSEvent) {if !isDragging {updateCursor(point(event))}}
    override func mouseExited(with event:NSEvent) {if !isDragging {NSCursor.arrow.set()}}
    override func mouseDown(with event:NSEvent) {
        window?.makeFirstResponder(self)
        let p=point(event)
        beginDrag(at:p,shiftHeld:event.modifierFlags.contains(.shift))
        updateCursor(p)
    }
    override func mouseDragged(with event:NSEvent) {
        let p=point(event)
        dragTo(p,shiftHeld:event.modifierFlags.contains(.shift))
        updateCursor(p)
    }
    override func mouseUp(with event:NSEvent) {
        if didMove {dragTo(point(event),shiftHeld:event.modifierFlags.contains(.shift))}
        endDrag()
        if bounds.contains(convert(event.locationInWindow,from:nil)) {updateCursor(point(event))}
        else {NSCursor.arrow.set()}
    }
    func beginDrag(at start:CGPoint,shiftHeld:Bool) {
        let rect=currentCrop.rect
        switch CropDragTarget.hit(start,rect:rect,imageSize:imageFrame.size) {
        case .rotate:
            drag=DragState(rect:rect,handle:.new,start:start,last:start,shiftHeld:shiftHeld,
                           rotation:CropRotationDrag(start:start,imageSize:imageFrame.size,angle:currentCrop.angle))
            updateGuides()
        case .crop(let handle):
            drag=DragState(rect:rect,handle:handle,start:start,last:start,shiftHeld:shiftHeld,rotation:nil)
        }
        didMove=false;freeResizePending=false;lastPublication=ProcessInfo.processInfo.systemUptime
    }
    func dragTo(_ point:CGPoint,shiftHeld:Bool) {
        guard var state=drag else{return}
        if !didMove && hypot((point.x-state.start.x)*imageFrame.width,(point.y-state.start.y)*imageFrame.height)<2 {return}
        didMove=true
        if var rotation=state.rotation {
            var next=currentCrop
            next.angle=rotation.update(point,imageSize:imageFrame.size)
            if next != currentCrop {
                currentCrop=next
                updatePhotoGeometry()
                schedulePublication()
            }
            state.rotation=rotation;state.last=point;drag=state
            return
        }
        if shiftHeld != state.shiftHeld {
            if state.handle == .new {
                let left=state.last.x<state.start.x,top=state.last.y<state.start.y
                state.handle=left ? (top ? .topLeft:.bottomLeft):(top ? .topRight:.bottomRight)
            }
            state.rect=currentCrop.rect;state.start=state.last;state.shiftHeld=shiftHeld
        }
        let locked=CropHandleLayout.aspect(shiftHeld:shiftHeld,original:state.rect)
        var next=currentCrop
        next.setRect(state.handle.dragged(rect:state.rect,start:state.start,end:point,aspect:locked))
        if next != currentCrop {
            if shiftHeld && state.handle != .move {freeResizePending=true}
            currentCrop=next
            updateGuides()
            schedulePublication()
        }
        state.last=point;drag=state
    }
    func endDrag() {
        let wasRotating=isRotatingDrag
        drag=nil;didMove=false
        if wasRotating {updateGuides()}
        pendingPublication?.cancel();pendingPublication=nil
        publishLive()
        if freeResizePending {freeResizePending=false;onFreeResize?()}
        onCropChange?(currentCrop)
    }
    private func schedulePublication() {
        let delay=Self.publicationInterval-(ProcessInfo.processInfo.systemUptime-lastPublication)
        if delay<=0 {
            pendingPublication?.cancel();pendingPublication=nil;publishLive()
        } else if pendingPublication==nil {
            let work=DispatchWorkItem{[weak self] in
                guard let self=self else{return}
                self.pendingPublication=nil;self.publishLive()
            }
            pendingPublication=work
            DispatchQueue.main.asyncAfter(deadline:.now()+delay,execute:work)
        }
    }
    private func publishLive() {
        lastPublication=ProcessInfo.processInfo.systemUptime
        guard publishedCrop != currentCrop else{return}
        publishedCrop=currentCrop;onLiveCropChange?(currentCrop)
    }
    override func viewWillMove(toWindow newWindow:NSWindow?) {
        if newWindow==nil {pendingPublication?.cancel();pendingPublication=nil;drag=nil;NSCursor.arrow.set()}
        super.viewWillMove(toWindow:newWindow)
    }
}
