import AppKit
import SwiftUI
import QuartzCore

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
            .allowsHitTesting(enabled)
            .onChange(of:pressed){_,value in onHold(value && enabled)}
            .onChange(of:enabled){_,value in if !value {onHold(false)}}
            .onDisappear{onHold(false)}
            .help("Hold to see original RAW (Space)")
            .accessibilityLabel("Compare original RAW")
            .accessibilityHint("Hold the button, or hold Space")
            .accessibilityAddTraits(.isButton)
    }
}

struct CropEditorView:View {
    let image:NSImage
    let sourceSize:CGSize
    let outputDimensions:(Int,Int)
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
        .background(.regularMaterial,in:RoundedRectangle(cornerRadius:7))
    }
    private var aspectControls:some View {
        HStack(spacing:5) {
            Picker("Aspect",selection:$aspect) {
                ForEach(Aspect.allCases){choice in Text(choice.rawValue).tag(choice)}
            }.labelsHidden().frame(width:92).focusEffectDisabled()
             .help("Crop aspect ratio")
            Button {rotate(-1)} label:{Image(systemName:"rotate.left")}.help("Rotate 90° left")
            Button {rotate(1)} label:{Image(systemName:"rotate.right")}.help("Rotate 90° right")
        }.controlSize(.small).focusEffectDisabled().fixedSize()
    }
    private var straightenControls:some View {
        HStack(spacing:6) {
            Text("Straighten").font(.caption)
            Slider(value:$crop.angle,in:-45...45,onEditingChanged:{rotating=$0})
                .frame(width:145).focusEffectDisabled()
                .accessibilityLabel("Straighten angle")
            Text(String(format:"%+.1f°",crop.angle)).font(.caption.monospacedDigit()).frame(width:52,alignment:.trailing)
            Toggle("Grid",isOn:$grid).toggleStyle(.switch).controlSize(.small).focusEffectDisabled()
        }.fixedSize()
    }
    private var actionControls:some View {
        HStack(spacing:5) {
            Button("Reset"){crop = .identity;aspect = .current}
            Button("Cancel",action:onCancel)
            Button("Apply",action:onApply).buttonStyle(.borderedProminent)
        }.controlSize(.small).focusEffectDisabled().fixedSize()
    }
    var body:some View {
        VStack(spacing:8) {
            controls
            GeometryReader {geo in
                let scale=min(geo.size.width/max(1,orientedSize.width),geo.size.height/max(1,orientedSize.height))
                let canvas=CGSize(width:max(1,orientedSize.width*scale),height:max(1,orientedSize.height*scale))
                CropCanvas(image:image,sourceSize:sourceSize,canvas:canvas,crop:$crop,
                           grid:grid,rotating:rotating,onFreeResize:{aspect = .current})
                    .frame(width:canvas.width,height:canvas.height)
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            let (w,h)=crop.nativeDimensions(width:Int(sourceSize.width),height:Int(sourceSize.height))
            Text("Drag to resize · ⇧ change aspect · Crop \(w) × \(h) · Output \(outputDimensions.0) × \(outputDimensions.1)")
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.65)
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
    let grid:Bool
    let rotating:Bool
    let onFreeResize:()->Void

    func makeNSView(context:Context)->NativeCropCanvas {
        NativeCropCanvas(frame:CGRect(origin:.zero,size:canvas))
    }
    func updateNSView(_ view:NativeCropCanvas,context:Context) {
        let binding=$crop
        view.onCropChange={binding.wrappedValue=$0}
        view.onFreeResize=onFreeResize
        view.configure(image:image,sourceSize:sourceSize,crop:crop,grid:grid,rotating:rotating)
    }
}

/// A cached photo layer plus lightweight vector guide layers. Mouse events
/// update the guides immediately; SwiftUI dimensions are coalesced to 15 Hz
/// with an exact final update on mouse-up.
final class NativeCropCanvas:NSView {
    static let publicationInterval=1.0/15.0
    private let photoLayer=CALayer()
    private let shadeLayer=CAShapeLayer()
    private let gridLayer=CAShapeLayer()
    private let borderLayer=CAShapeLayer()
    private let handlesLayer=CAShapeLayer()
    private var photo:NSImage?
    private var sourceSize=CGSize.zero
    private var grid=true,rotating=false
    private var geometrySize=CGSize.zero
    private var transformCrop=CropSettings.identity
    private(set) var currentCrop=CropSettings.identity
    private var publishedCrop=CropSettings.identity
    var onCropChange:((CropSettings)->Void)?
    var onFreeResize:(()->Void)?
    private struct DragState {
        var rect:CGRect
        var handle:CropHandle
        var start:CGPoint
        var last:CGPoint
        var shiftHeld:Bool
    }
    private var drag:DragState?
    private var didMove=false
    private var freeResizePending=false
    private var freeResizeNotified=false
    private var lastPublication=0.0
    private var pendingPublication:DispatchWorkItem?
    override var isFlipped:Bool {true}
    override var mouseDownCanMoveWindow:Bool {false}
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
        shadeLayer.fillRule = .evenOdd
        shadeLayer.fillColor=NSColor.black.withAlphaComponent(0.55).cgColor
        gridLayer.fillColor=nil;gridLayer.lineWidth=0.7
        borderLayer.fillColor=nil;borderLayer.strokeColor=NSColor.white.cgColor;borderLayer.lineWidth=1
        handlesLayer.fillColor=NSColor.white.cgColor;handlesLayer.strokeColor=NSColor.black.withAlphaComponent(0.65).cgColor
        handlesLayer.lineWidth=1
        [photoLayer,shadeLayer,gridLayer,borderLayer,handlesLayer].forEach{root.addSublayer($0)}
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
            for guide in [shadeLayer,gridLayer,borderLayer,handlesLayer] {guide.frame=bounds}
        }
    }
    private func updateGuides() {
        let rect=currentCrop.rect
        let r=CGRect(x:rect.minX*bounds.width,y:rect.minY*bounds.height,width:rect.width*bounds.width,height:rect.height*bounds.height)
        let mask=CGMutablePath();mask.addRect(bounds);mask.addRect(r)
        let lines=CGMutablePath()
        if grid {
            let count=rotating ? 9:3
            for i in 1..<count {
                let fraction=Double(i)/Double(count)
                let x=r.minX+r.width*fraction,y=r.minY+r.height*fraction
                lines.move(to:CGPoint(x:x,y:r.minY));lines.addLine(to:CGPoint(x:x,y:r.maxY))
                lines.move(to:CGPoint(x:r.minX,y:y));lines.addLine(to:CGPoint(x:r.maxX,y:y))
            }
        }
        let handles=CGMutablePath(),half=CropHandleLayout.size/2
        for p in [CGPoint(x:r.minX,y:r.minY),CGPoint(x:r.midX,y:r.minY),CGPoint(x:r.maxX,y:r.minY),
                  CGPoint(x:r.minX,y:r.midY),CGPoint(x:r.maxX,y:r.midY),
                  CGPoint(x:r.minX,y:r.maxY),CGPoint(x:r.midX,y:r.maxY),CGPoint(x:r.maxX,y:r.maxY)] {
            let x=min(max(half,p.x),max(half,bounds.width-half))
            let y=min(max(half,p.y),max(half,bounds.height-half))
            handles.addRoundedRect(in:CGRect(x:x-half,y:y-half,width:CropHandleLayout.size,height:CropHandleLayout.size),cornerWidth:2,cornerHeight:2)
        }
        withoutAnimation {
            shadeLayer.path=mask
            borderLayer.path=CGPath(rect:r,transform:nil)
            gridLayer.path=lines
            gridLayer.strokeColor=NSColor.white.withAlphaComponent(rotating ? 0.56:0.65).cgColor
            handlesLayer.path=handles
        }
    }
    private func normalized(_ p:CGPoint)->CGPoint {CGPoint(x:p.x/max(1,bounds.width),y:p.y/max(1,bounds.height))}
    private func point(_ event:NSEvent)->CGPoint {normalized(convert(event.locationInWindow,from:nil))}
    override func mouseDown(with event:NSEvent) {beginDrag(at:point(event),shiftHeld:event.modifierFlags.contains(.shift))}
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
        didMove=false;freeResizePending=false;freeResizeNotified=false;lastPublication=ProcessInfo.processInfo.systemUptime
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
            if shiftHeld && state.handle != .move && !freeResizeNotified {freeResizePending=true;freeResizeNotified=true}
            currentCrop=next
            updateGuides()
            schedulePublication()
        }
        state.last=point;drag=state
    }
    func endDrag() {
        drag=nil;didMove=false
        pendingPublication?.cancel();pendingPublication=nil
        publish()
    }
    private func schedulePublication() {
        let delay=Self.publicationInterval-(ProcessInfo.processInfo.systemUptime-lastPublication)
        if delay<=0 {
            pendingPublication?.cancel();pendingPublication=nil;publish()
        } else if pendingPublication==nil {
            let work=DispatchWorkItem{[weak self] in
                guard let self=self else{return}
                self.pendingPublication=nil;self.publish()
            }
            pendingPublication=work
            DispatchQueue.main.asyncAfter(deadline:.now()+delay,execute:work)
        }
    }
    private func publish() {
        lastPublication=ProcessInfo.processInfo.systemUptime
        if freeResizePending {freeResizePending=false;onFreeResize?()}
        guard publishedCrop != currentCrop else{return}
        publishedCrop=currentCrop;onCropChange?(currentCrop)
    }
    override func viewWillMove(toWindow newWindow:NSWindow?) {
        if newWindow==nil {pendingPublication?.cancel();pendingPublication=nil;drag=nil}
        super.viewWillMove(toWindow:newWindow)
    }
}
