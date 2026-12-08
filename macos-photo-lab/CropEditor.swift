import AppKit
import SwiftUI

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
    @Binding var crop:CropSettings
    let onApply:()->Void
    let onCancel:()->Void
    @State private var aspect:Aspect = .free
    @State private var grid=true
    @State private var rotating=false

    enum Aspect:String,CaseIterable,Identifiable {
        case free="Free",original="Original",square="1:1",threeTwo="3:2",fourThree="4:3",sixteenNine="16:9",twoThree="2:3",threeFour="3:4",nineSixteen="9:16"
        var id:Self {self}
        func ratio(original:Double)->Double? {
            switch self {
            case .free:return nil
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
        crop.rotateQuarter(direction);aspect = .free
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
            Button("Reset"){crop = .identity;aspect = .free}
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
                           aspect:normalizedAspect,grid:grid,rotating:rotating)
                    .frame(width:canvas.width,height:canvas.height)
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            let (w,h)=crop.nativeDimensions(width:Int(sourceSize.width),height:Int(sourceSize.height))
            Text("Drag handles to crop · ⌘ drag to lock aspect · drag inside to move · \(w) × \(h)")
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.65)
        }
        .onChange(of:aspect){_,_ in if let ratio=normalizedAspect {crop.constrain(aspect:ratio)}}
    }
}

private struct CropCanvas:View {
    let image:NSImage
    let sourceSize:CGSize
    let canvas:CGSize
    @Binding var crop:CropSettings
    let aspect:Double?
    let grid:Bool
    let rotating:Bool
    private struct DragState {
        let rect:CGRect
        let handle:CropHandle
        let start:CGPoint
    }
    @State private var drag:DragState?

    private func normalized(_ p:CGPoint)->CGPoint {CGPoint(x:p.x/max(1,canvas.width),y:p.y/max(1,canvas.height))}
    private var screenCrop:CGRect {
        let r=crop.sanitized.rect
        return CGRect(x:r.minX*canvas.width,y:r.minY*canvas.height,width:r.width*canvas.width,height:r.height*canvas.height)
    }
    private var transformedImage:some View {
        let odd=crop.sanitized.quarterTurns%2 != 0
        let scale=crop.coverScale(width:sourceSize.width,height:sourceSize.height)
        return Image(nsImage:image).resizable()
            .frame(width:odd ? canvas.height:canvas.width,height:odd ? canvas.width:canvas.height)
            .rotationEffect(.degrees(crop.totalAngle))
            .scaleEffect(scale)
            .frame(width:canvas.width,height:canvas.height)
            .clipped()
    }
    private var guides:some View {
        Canvas {context,size in
            let r=screenCrop
            var mask=Path(CGRect(origin:.zero,size:size));mask.addRect(r)
            context.fill(mask,with:.color(.black.opacity(0.55)),style:FillStyle(eoFill:true))
            context.stroke(Path(r),with:.color(.white),lineWidth:1)
            if grid {
                let count=rotating ? 9:3
                var lines=Path()
                for i in 1..<count {
                    let fraction=Double(i)/Double(count)
                    let x=r.minX+r.width*fraction,y=r.minY+r.height*fraction
                    lines.move(to:CGPoint(x:x,y:r.minY));lines.addLine(to:CGPoint(x:x,y:r.maxY))
                    lines.move(to:CGPoint(x:r.minX,y:y));lines.addLine(to:CGPoint(x:r.maxX,y:y))
                }
                context.stroke(lines,with:.color(.white.opacity(rotating ? 0.56:0.65)),lineWidth:0.7)
            }
            for p in [CGPoint(x:r.minX,y:r.minY),CGPoint(x:r.midX,y:r.minY),CGPoint(x:r.maxX,y:r.minY),
                      CGPoint(x:r.minX,y:r.midY),CGPoint(x:r.maxX,y:r.midY),
                      CGPoint(x:r.minX,y:r.maxY),CGPoint(x:r.midX,y:r.maxY),CGPoint(x:r.maxX,y:r.maxY)] {
                let half=CropHandleLayout.size/2
                let x=min(max(half,p.x),max(half,size.width-half))
                let y=min(max(half,p.y),max(half,size.height-half))
                let handle=CGRect(x:x-half,y:y-half,width:CropHandleLayout.size,height:CropHandleLayout.size)
                let shape=Path(roundedRect:handle,cornerRadius:2)
                context.fill(shape,with:.color(.white))
                context.stroke(shape,with:.color(.black.opacity(0.65)),lineWidth:1)
            }
        }.allowsHitTesting(false)
    }
    var body:some View {
        ZStack {
            Color.black
            transformedImage
            guides
        }
        .frame(width:canvas.width,height:canvas.height)
        .clipped()
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance:2)
            .onChanged{value in
                if drag==nil {
                    let start=normalized(value.startLocation),rect=crop.sanitized.rect
                    let tolerance=CGSize(width:CropHandleLayout.hitRadius/max(1,canvas.width),height:CropHandleLayout.hitRadius/max(1,canvas.height))
                    let hit=CropHandle.hit(start,rect:rect,tolerance:tolerance)
                    let handle=hit == .move && rect.width>=0.999 && rect.height>=0.999 ? CropHandle.new:hit
                    drag=DragState(rect:rect,handle:handle,start:start)
                }
                guard let drag=drag else{return}
                let locked=CropHandleLayout.aspect(preset:aspect,commandHeld:NSEvent.modifierFlags.contains(.command),original:drag.rect)
                crop.setRect(drag.handle.dragged(rect:drag.rect,start:drag.start,end:normalized(value.location),aspect:locked))
            }
            .onEnded{_ in drag=nil})
        .accessibilityLabel("Crop image, drag handles to resize or drag inside to move")
        .accessibilityHint("Hold Command during resizing to preserve the current aspect ratio")
        .help("Drag handles to resize. Hold Command to preserve aspect ratio. Drag inside to move or outside to draw a new crop.")
    }
}
