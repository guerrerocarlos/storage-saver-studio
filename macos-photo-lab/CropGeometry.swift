import Foundation
import CoreGraphics

/// Non-destructive crop in the straightened, quarter-turn-oriented canvas.
/// Coordinates are normalized with the origin at the upper-left.
/// Positive angles and quarter turns rotate the image clockwise.
struct CropSettings:Codable,Equatable {
    var x=0.0,y=0.0,width=1.0,height=1.0
    var angle=0.0
    var quarterTurns=0

    static let minimum=0.02
    static let identity=CropSettings()
    var sanitized:Self {
        func finite(_ value:Double,_ fallback:Double)->Double {value.isFinite ? value:fallback}
        var c=self
        c.width=max(Self.minimum,min(1,finite(width,1)))
        c.height=max(Self.minimum,min(1,finite(height,1)))
        c.x=max(0,min(1-c.width,finite(x,0)))
        c.y=max(0,min(1-c.height,finite(y,0)))
        c.angle=max(-45,min(45,finite(angle,0)))
        c.quarterTurns=(quarterTurns%4+4)%4
        return c
    }
    var isIdentity:Bool {sanitized==Self.identity}
    var rect:CGRect {CGRect(x:x,y:y,width:width,height:height)}
    var totalAngle:Double {Double(sanitized.quarterTurns)*90+sanitized.angle}
    var dictionary:[String:Any] {
        let c=sanitized
        return ["x":c.x,"y":c.y,"width":c.width,"height":c.height,"angle":c.angle,"quarter_turns":c.quarterTurns]
    }
    init() {}
    init(dictionary:[String:Any]) {
        func n(_ key:String,_ fallback:Double)->Double {(dictionary[key] as? NSNumber)?.doubleValue ?? fallback}
        x=n("x",0);y=n("y",0);width=n("width",1);height=n("height",1);angle=n("angle",0)
        let turns=n("quarter_turns",0)
        quarterTurns=turns.isFinite && abs(turns)<10000 ? Int(turns):0
        self=sanitized
    }
    func orientedSize(width:Double,height:Double)->CGSize {
        sanitized.quarterTurns%2==0 ? CGSize(width:width,height:height):CGSize(width:height,height:width)
    }
    /// Scale just enough to cover the canvas after straightening, so no
    /// blank corners are exported. Effective pixel dimensions shrink by it.
    func coverScale(width:Double,height:Double)->Double {
        let size=orientedSize(width:width,height:height)
        guard size.width>0,size.height>0 else{return 1}
        let radians=sanitized.angle*Double.pi/180
        let c=abs(cos(radians)),s=abs(sin(radians))
        return max(1,c+s*size.height/size.width,c+s*size.width/size.height)
    }
    func nativeDimensions(width:Int,height:Int)->(Int,Int) {
        let c=sanitized,size=c.orientedSize(width:Double(width),height:Double(height))
        let scale=c.coverScale(width:Double(width),height:Double(height))
        if c.isIdentity {return (width,height)}
        return (max(2,Int(floor(size.width*c.width/scale))),max(2,Int(floor(size.height*c.height/scale))))
    }
    mutating func rotateQuarter(_ direction:Int) {
        let c=sanitized
        if direction>0 {x=1-c.y-c.height;y=c.x;width=c.height;height=c.width;quarterTurns=c.quarterTurns+1}
        else {x=c.y;y=1-c.x-c.width;width=c.height;height=c.width;quarterTurns=c.quarterTurns-1}
        self=sanitized
    }

    /// Swap the crop's pixel dimensions without rotating the image.
    mutating func swapOrientation(imageSize:CGSize) {
        guard imageSize.width.isFinite,imageSize.height.isFinite,
              imageSize.width>0,imageSize.height>0 else{return}
        let r=sanitized.rect
        let swappedWidth=r.height*imageSize.height/imageSize.width
        let swappedHeight=r.width*imageSize.width/imageSize.height
        let scale=min(1/max(swappedWidth,swappedHeight),
                      max(1,Self.minimum/min(swappedWidth,swappedHeight)))
        let w=swappedWidth*scale,h=swappedHeight*scale
        setRect(CGRect(x:r.midX-w/2,y:r.midY-h/2,width:w,height:h))
    }

    mutating func setRect(_ r:CGRect) {
        x=r.minX;y=r.minY;width=r.width;height=r.height
        self=sanitized
    }

    /// Fit a requested normalized aspect ratio inside an existing rectangle.
    mutating func constrain(aspect:Double) {
        guard aspect.isFinite,aspect>0 else{return}
        let r=sanitized.rect
        var w=r.width,h=r.height
        if w/h>aspect {w=h*aspect} else {h=w/aspect}
        setRect(CGRect(x:r.midX-w/2,y:r.midY-h/2,width:w,height:h))
    }
}

enum CropHandleLayout {
    static let size=14.0
    static let hitRadius=20.0
    static func aspect(shiftHeld:Bool,original:CGRect)->Double? {
        return !shiftHeld && original.height>0 ? original.width/original.height:nil
    }
}

enum CropHandle:Equatable {
    case move,new,topLeft,top,topRight,left,right,bottomLeft,bottom,bottomRight

    static func hit(_ point:CGPoint,rect:CGRect,tolerance:CGSize)->Self {
        let dl=abs(point.x-rect.minX),dr=abs(point.x-rect.maxX)
        let dt=abs(point.y-rect.minY),db=abs(point.y-rect.maxY)
        // A tight crop may have overlapping hit areas; favor the nearer edge.
        let l=dl<=tolerance.width && dl<=dr,r=dr<=tolerance.width && dr<dl
        let t=dt<=tolerance.height && dt<=db,b=db<=tolerance.height && db<dt
        if l&&t{return .topLeft};if r&&t{return .topRight}
        if l&&b{return .bottomLeft};if r&&b{return .bottomRight}
        if point.x>=rect.minX-tolerance.width && point.x<=rect.maxX+tolerance.width {
            if t{return .top};if b{return .bottom}
        }
        if point.y>=rect.minY-tolerance.height && point.y<=rect.maxY+tolerance.height {
            if l{return .left};if r{return .right}
        }
        return rect.contains(point) ? .move:.new
    }

    /// Move or resize using the original gesture rectangle. Aspect-locked
    /// corners pin the opposite corner; edge drags preserve the center.
    func dragged(rect:CGRect,start:CGPoint,end:CGPoint,aspect:Double?=nil)->CGRect {
        let dx=end.x-start.x,dy=end.y-start.y,minSize=CropSettings.minimum
        func clamp(_ v:Double,_ lo:Double,_ hi:Double)->Double {max(lo,min(hi,v))}
        if self == .move {
            return CGRect(x:clamp(rect.minX+dx,0,1-rect.width),y:clamp(rect.minY+dy,0,1-rect.height),width:rect.width,height:rect.height)
        }
        var l=rect.minX,r=rect.maxX,t=rect.minY,b=rect.maxY
        let left=[.left,.topLeft,.bottomLeft].contains(self),right=[.right,.topRight,.bottomRight].contains(self)
        let top=[.top,.topLeft,.topRight].contains(self),bottom=[.bottom,.bottomLeft,.bottomRight].contains(self)
        if self == .new {
            let sx=clamp(start.x,0,1),sy=clamp(start.y,0,1),ex=clamp(end.x,0,1),ey=clamp(end.y,0,1)
            l=min(sx,ex);r=max(sx,ex);t=min(sy,ey);b=max(sy,ey)
            if r-l<minSize {l=clamp(l,0,1-minSize);r=l+minSize}
            if b-t<minSize {t=clamp(t,0,1-minSize);b=t+minSize}
        } else {
            if left {l=clamp(l+dx,0,r-minSize)}
            if right {r=clamp(r+dx,l+minSize,1)}
            if top {t=clamp(t+dy,0,b-minSize)}
            if bottom {b=clamp(b+dy,t+minSize,1)}
        }
        guard let aspect=aspect,aspect.isFinite,aspect>0 else{return CGRect(x:l,y:t,width:r-l,height:b-t)}
        let anchorX=left ? rect.maxX:(right ? rect.minX:(self == .new ? start.x:rect.midX))
        let anchorY=top ? rect.maxY:(bottom ? rect.minY:(self == .new ? start.y:rect.midY))
        let sx:Double=left || (self == .new && end.x<start.x) ? -1:1
        let sy:Double=top || (self == .new && end.y<start.y) ? -1:1
        let horizontal=left||right||self == .new,vertical=top||bottom||self == .new
        var w=r-l,h=b-t
        if horizontal && !vertical {h=w/aspect}
        else if vertical && !horizontal {w=h*aspect}
        else if w/h>aspect {h=w/aspect} else {w=h*aspect}
        let maxW=horizontal ? (sx<0 ? anchorX:1-anchorX):2*min(anchorX,1-anchorX)
        let maxH=vertical ? (sy<0 ? anchorY:1-anchorY):2*min(anchorY,1-anchorY)
        let scale=min(1,maxW/max(w,1e-9),maxH/max(h,1e-9))
        w*=scale;h*=scale
        // At the edge there may not be room for the locked minimum; keep
        // the previous valid crop rather than creating a degenerate rect.
        guard w>=minSize,h>=minSize else{return rect}
        let x=horizontal ? (sx<0 ? anchorX-w:anchorX):anchorX-w/2
        let y=vertical ? (sy<0 ? anchorY-h:anchorY):anchorY-h/2
        return CGRect(x:x,y:y,width:w,height:h)
    }
}

/// The crop remains normalized to the fitted image, not the surrounding
/// black canvas. Reserve a small margin even on matching aspect ratios.
enum CropCanvasLayout {
    static let rotationMargin=32.0

    static func imageFrame(in bounds:CGRect,orientedSize:CGSize)->CGRect {
        guard bounds.width>0,bounds.height>0,orientedSize.width>0,orientedSize.height>0 else{return .zero}
        let margin=min(rotationMargin,bounds.width/6,bounds.height/6)
        let available=bounds.insetBy(dx:margin,dy:margin)
        let scale=min(available.width/orientedSize.width,available.height/orientedSize.height)
        let w=orientedSize.width*scale,h=orientedSize.height*scale
        return CGRect(x:bounds.midX-w/2,y:bounds.midY-h/2,width:w,height:h)
    }

    static func normalized(_ point:CGPoint,in image:CGRect)->CGPoint {
        CGPoint(x:(point.x-image.minX)/max(1,image.width),y:(point.y-image.minY)/max(1,image.height))
    }
}

enum CropDragTarget:Equatable {
    case crop(CropHandle),rotate
    static func hit(_ point:CGPoint,rect:CGRect,imageSize:CGSize)->Self {
        let tolerance=CGSize(width:CropHandleLayout.hitRadius/max(1,imageSize.width),
                             height:CropHandleLayout.hitRadius/max(1,imageSize.height))
        let hit=CropHandle.hit(point,rect:rect,tolerance:tolerance)
        // Keep the generous resize hit regions, including the portion of a
        // handle just outside the image. The rest of the black margin rotates.
        if hit == .new && (!(0...1).contains(point.x) || !(0...1).contains(point.y)) {return .rotate}
        return .crop(hit == .move && rect.width>=0.999 && rect.height>=0.999 ? .new:hit)
    }
}

/// Angular tracking is measured in actual screen points, not the normalized
/// canvas (which would distort angles for non-square images). Positive motion
/// in the flipped AppKit canvas is clockwise, matching the stored crop angle.
/// Unwrapping preserves smooth motion at ±180° and the limits.
struct CropRotationDrag {
    private var previousBearing:Double?
    private(set) var angle:Double
    init(start:CGPoint,imageSize:CGSize,angle:Double) {
        previousBearing=Self.bearing(start,imageSize:imageSize)
        self.angle=max(-45,min(45,angle))
    }
    private static func bearing(_ point:CGPoint,imageSize:CGSize)->Double? {
        let dx=(point.x-0.5)*imageSize.width,dy=(point.y-0.5)*imageSize.height
        guard hypot(dx,dy)>=8 else{return nil}
        return atan2(dy,dx)*180/Double.pi
    }
    mutating func update(_ point:CGPoint,imageSize:CGSize)->Double {
        guard let next=Self.bearing(point,imageSize:imageSize) else {previousBearing=nil;return angle}
        defer {previousBearing=next}
        guard let previousBearing else{return angle}
        var delta=next-previousBearing
        if delta>180 {delta-=360}
        if delta < -180 {delta+=360}
        angle=max(-45,min(45,angle+delta))
        return angle
    }
}
