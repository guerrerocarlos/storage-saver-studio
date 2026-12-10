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
            .background(Color.white.opacity(pressed ? 0.21:0.06),in:Capsule())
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
        .background(Color(white:0.065),in:RoundedRectangle(cornerRadius:7))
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
            Text(String(format:"%+.1f°",crop.angle)).font(.caption.monospacedDigit()).frame(width:52,alignment:.trailing)
            Toggle("Grid",isOn:$grid).toggleStyle(.switch).controlSize(.small).focusEffectDisabled().pointingCursor()
        }.fixedSize()
    }
    private var actionControls:some View {
        HStack(spacing:5) {
            Button("Reset"){crop = .identity;aspect = .current}.pointingCursor()
            Button("Cancel",action:onCancel).pointingCursor()
            Button("Apply",action:onApply).buttonStyle(.borderedProminent).pointingCursor()
        }.controlSize(.small).focusEffectDisabled().fixedSize()
    }
    var body:some View {
        VStack(spacing:8) {
            controls
            GeometryReader {geo in
                let scale=min(geo.size.width/max(1,orientedSize.width),geo.size.height/max(1,orientedSize.height))
                let canvas=CGSize(width:max(1,orientedSize.width*scale),height:max(1,orientedSize.height*scale))
                CropCanvas(image:image,sourceSize:sourceSize,canvas:canvas,crop:$crop,session:session,
                           grid:grid,rotating:rotating,onFreeResize:{aspect = .current})
                    .frame(width:canvas.width,height:canvas.height)
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            CropLiveReader(live:session.live) {live in
                let value=live ?? crop
                let (w,h)=value.nativeDimensions(width:Int(sourceSize.width),height:Int(sourceSize.height))
                let output=outputDimensions(value)
                Text("Drag to resize · ⇧ change aspect · ↩ apply · Crop \(w) × \(h) · Output \(output.0) × \(output.1)")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.65)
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
    private let photoLayer=CALayer()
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
    }
    private var drag:DragState?
    var isDragging:Bool {drag != nil}
    private var didMove=false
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
        root.backgroundColor=NSColor.black.cgColor
        root.masksToBounds=true
        root.isGeometryFlipped=true
        photoLayer.contentsGravity = .resize
        photoLayer.minificationFilter = .linear
        photoLayer.magnificationFilter = .linear
        shadeLayers.forEach{$0.backgroundColor=NSColor.black.withAlphaComponent(0.55).cgColor}
        gridLayers.forEach{$0.backgroundColor=NSColor.white.withAlphaComponent(0.65).cgColor}
        borderLayers.forEach{$0.backgroundColor=NSColor.white.cgColor}
        handleLayers.forEach {
            $0.backgroundColor=NSColor.white.cgColor
            $0.borderColor=NSColor.black.withAlphaComponent(0.65).cgColor
            $0.borderWidth=1;$0.cornerRadius=2
        }
        ([photoLayer]+shadeLayers+gridLayers+borderLayers+handleLayers).forEach{root.addSublayer($0)}
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Crop image")
        setAccessibilityHelp("Drag handles to resize. Hold Shift to change aspect ratio. Drag inside to move or outside to draw a new crop.")
    }
    required init?(coder:NSCoder){fatalError("init(coder:) has not been implemented")}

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
        if old != currentCrop || guideStyleChanged || sizeChanged || photoChanged {updateGuides()}
    }
    override func layout() {
        super.layout()
        if geometrySize != bounds.size {updatePhotoGeometry();updateGuides()}
    }
    private func updatePhotoGeometry() {
        geometrySize=bounds.size;transformCrop=currentCrop
        let odd=currentCrop.quarterTurns%2 != 0
        let scale=currentCrop.coverScale(width:sourceSize.width,height:sourceSize.height)
        withoutAnimation {
            photoLayer.bounds=CGRect(x:0,y:0,width:odd ? bounds.height:bounds.width,height:odd ? bounds.width:bounds.height)
            photoLayer.position=CGPoint(x:bounds.midX,y:bounds.midY)
            photoLayer.setAffineTransform(CGAffineTransform(rotationAngle:currentCrop.totalAngle*Double.pi/180).scaledBy(x:scale,y:scale))
        }
    }
    private func updateGuides() {
        let rect=currentCrop.rect
        let r=CGRect(x:rect.minX*bounds.width,y:rect.minY*bounds.height,width:rect.width*bounds.width,height:rect.height*bounds.height)
        let shadeFrames=[
            CGRect(x:0,y:0,width:bounds.width,height:r.minY),
            CGRect(x:0,y:r.maxY,width:bounds.width,height:max(0,bounds.height-r.maxY)),
            CGRect(x:0,y:r.minY,width:r.minX,height:r.height),
            CGRect(x:r.maxX,y:r.minY,width:max(0,bounds.width-r.maxX),height:r.height)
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
        let count=rotating ? 9:3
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
                let x=min(max(half,p.x),max(half,bounds.width-half))
                let y=min(max(half,p.y),max(half,bounds.height-half))
                handleLayers[i].frame=CGRect(x:x-half,y:y-half,width:CropHandleLayout.size,height:CropHandleLayout.size)
            }
        }
    }
    private func normalized(_ p:CGPoint)->CGPoint {CGPoint(x:p.x/max(1,bounds.width),y:p.y/max(1,bounds.height))}
    private func point(_ event:NSEvent)->CGPoint {normalized(convert(event.locationInWindow,from:nil))}
    override func mouseDown(with event:NSEvent) {
        window?.makeFirstResponder(self)
        beginDrag(at:point(event),shiftHeld:event.modifierFlags.contains(.shift))
    }
    override func mouseDragged(with event:NSEvent) {dragTo(point(event),shiftHeld:event.modifierFlags.contains(.shift))}
    override func mouseUp(with event:NSEvent) {
        if didMove {dragTo(point(event),shiftHeld:event.modifierFlags.contains(.shift))}
        endDrag()
    }
    func beginDrag(at start:CGPoint,shiftHeld:Bool) {
        let rect=currentCrop.rect
        let tolerance=CGSize(width:CropHandleLayout.hitRadius/max(1,bounds.width),height:CropHandleLayout.hitRadius/max(1,bounds.height))
        let hit=CropHandle.hit(start,rect:rect,tolerance:tolerance)
        let handle=hit == .move && rect.width>=0.999 && rect.height>=0.999 ? CropHandle.new:hit
        drag=DragState(rect:rect,handle:handle,start:start,last:start,shiftHeld:shiftHeld)
        didMove=false;freeResizePending=false;lastPublication=ProcessInfo.processInfo.systemUptime
    }
    func dragTo(_ point:CGPoint,shiftHeld:Bool) {
        guard var state=drag else{return}
        if !didMove && hypot((point.x-state.start.x)*bounds.width,(point.y-state.start.y)*bounds.height)<2 {return}
        didMove=true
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
        drag=nil;didMove=false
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
        if newWindow==nil {pendingPublication?.cancel();pendingPublication=nil;drag=nil}
        super.viewWillMove(toWindow:newWindow)
    }
}
