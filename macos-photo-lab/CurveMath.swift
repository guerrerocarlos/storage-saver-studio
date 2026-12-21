import Foundation

/// Monotonic-input cubic segments. Control x coordinates are fractions
/// of a segment; control y coordinates are absolute output luminance.
struct BezierCurve: Equatable {
    var x:[Double]
    var y:[Double]
    var handles:[[Double]]
    static func linear(_ x:[Double],_ y:[Double])->BezierCurve {
        let controls:[[Double]]=zip(y,y.dropFirst()).map { a,b in
            let delta=b-a
            return [1.0/3,a+delta/3,2.0/3,a+2*delta/3]
        }
        return BezierCurve(x:x,y:y,handles:controls)
    }
    func control(_ i:Int)->[CGPoint] {
        let a=x[i],b=x[i+1],d=b-a,c=handles[i]
        return [CGPoint(x:a,y:y[i]),CGPoint(x:a+d*c[0],y:c[1]),
                CGPoint(x:a+d*c[2],y:c[3]),CGPoint(x:b,y:y[i+1])]
    }
    static func mix(_ a:CGPoint,_ b:CGPoint,_ t:Double)->CGPoint {
        CGPoint(x:a.x+(b.x-a.x)*t,y:a.y+(b.y-a.y)*t)
    }
    func point(_ i:Int,_ t:Double)->CGPoint {
        let p=control(i),u=1-t
        return CGPoint(x:u*u*u*p[0].x+3*u*u*t*p[1].x+3*u*t*t*p[2].x+t*t*t*p[3].x,
                       y:u*u*u*p[0].y+3*u*u*t*p[1].y+3*u*t*t*p[2].y+t*t*t*p[3].y)
    }
    func segment(_ input:Double)->Int {max(0,min(x.count-2,(x.firstIndex(where:{$0>input}) ?? x.count-1)-1))}
    func parameter(_ i:Int,_ input:Double)->Double {
        var lo=0.0,hi=1.0
        for _ in 0..<45 {
            let m=(lo+hi)/2
            if point(i,m).x<input {lo=m}else{hi=m}
        }
        return (lo+hi)/2
    }
    static func clamp(_ x:Double)->Double {max(0,min(1,x))}
    mutating func insert(at input:Double)->Int? {
        let i=segment(input)
        guard input>x[i]+1e-7,input<x[i+1]-1e-7 else{return nil}
        let t=parameter(i,input),p=control(i)
        let a=Self.mix(p[0],p[1],t),b=Self.mix(p[1],p[2],t),c=Self.mix(p[2],p[3],t)
        let d=Self.mix(a,b,t),e=Self.mix(b,c,t),m=Self.mix(d,e,t)
        func normalized(_ p:CGPoint,_ q:CGPoint,_ first:CGPoint,_ last:CGPoint)->[Double] {
            let w=last.x-first.x
            var u=Self.clamp((p.x-first.x)/w),v=Self.clamp((q.x-first.x)/w)
            // Preserve strict ordering for the portable renderer.
            if u>=v {u=max(0,min(0.999999,v-0.000001));v=min(1,max(u+0.000001,v))}
            return [u,Self.clamp(p.y),v,Self.clamp(q.y)]
        }
        let left=normalized(a,d,p[0],m),right=normalized(e,c,m,p[3])
        x.insert(m.x,at:i+1);y.insert(m.y,at:i+1)
        handles.replaceSubrange(i...i,with:[left,right])
        return i+1
    }
    /// Bake a curve to direct luminance knots, adding samples only where
    /// linear interpolation departs from the cubic by more than tolerance.
    func baked(tolerance:Double=0.0005)->([Double],[Double]) {
        var xs=[x[0]],ys=[y[0]]
        for i in handles.indices {
            func recurse(_ ta:Double,_ tb:Double,_ a:CGPoint,_ b:CGPoint,_ depth:Int) {
                let span=b.x-a.x
                let t1=ta+(tb-ta)*0.25,tm=(ta+tb)/2,t3=ta+(tb-ta)*0.75
                let checks=[point(i,t1),point(i,tm),point(i,t3)]
                let error=checks.map{q in abs(q.y-(a.y+(b.y-a.y)*(q.x-a.x)/max(span,1e-15)))}.max() ?? 0
                if depth<9 && error>tolerance {
                    let m=checks[1];recurse(ta,tm,a,m,depth+1);recurse(tm,tb,m,b,depth+1)
                } else {
                    if b.x>xs.last! {xs.append(b.x);ys.append(Self.clamp(b.y))}
                }
            }
            recurse(0,1,point(i,0),point(i,1),0)
        }
        return (xs,ys)
    }
    func value(_ input:Double)->Double {
        if input<=x[0]{return y[0]}
        if input>=x.last!{return y.last!}
        let i=segment(input);return point(i,parameter(i,input)).y
    }
}

/// The editable baseline uses direct luminance knots, including in legacy
/// profiles migrated from Bézier curves. Hit testing is in screen points.
struct LuminanceKnots:Codable,Equatable {
    var inputs:[Double]
    var outputs:[Double]
    static func scale(_ x:Double,log:Bool)->Double {log ? log1p(x*10000)/log1p(10000):x}
    static func unscale(_ x:Double,log:Bool)->Double {log ? expm1(x*log1p(10000))/10000:x}
    func hit(_ location:CGPoint,size:CGSize,log:Bool)->Int? {
        var best:Int?,distance=7.0
        for i in inputs.indices {
            let dx=Self.scale(inputs[i],log:log)*size.width-location.x
            let dy=(1-outputs[i])*size.height-location.y
            let d=hypot(dx,dy)
            if d<=distance {best=i;distance=d}
        }
        return best
    }
    mutating func press(_ location:CGPoint,size:CGSize,log:Bool)->Int? {
        guard size.width>0,size.height>0,inputs.count==outputs.count else{return nil}
        if let index=hit(location,size:size,log:log) {return index}
        let x=BezierCurve.clamp(Self.unscale(BezierCurve.clamp(location.x/size.width),log:log))
        let i=inputs.firstIndex(where:{$0>=x}) ?? inputs.count
        // Never create duplicate input coordinates, even at the graph edges.
        if i<inputs.count && inputs[i]-x<1e-8 {return i}
        if i>0 && x-inputs[i-1]<1e-8 {return i-1}
        inputs.insert(x,at:i)
        outputs.insert(BezierCurve.clamp(1-location.y/size.height),at:i)
        return i
    }
    mutating func remove(at index:Int) {
        guard inputs.indices.contains(index) else{return}
        inputs.remove(at:index);outputs.remove(at:index)
    }
}

extension LuminanceKnots {
    var valid:Bool {
        inputs.count==outputs.count && (inputs+outputs).allSatisfy{$0.isFinite && (0...1).contains($0)} &&
        zip(inputs,inputs.dropFirst()).allSatisfy{$0<$1}
    }
    func value(at x:Double)->Double {
        guard let upper=inputs.firstIndex(where:{$0>x}) else{return outputs.last!}
        if upper==0 {return outputs[0]}
        let lower=upper-1
        let t=(x-inputs[lower])/(inputs[upper]-inputs[lower])
        return outputs[lower]+t*(outputs[upper]-outputs[lower])
    }
}

extension LuminanceKnots {
    /// Shape-preserving cubic Hermite tangents. Match the automatic curve in tone.js.
    func automaticTangents()->[Double] {
        guard inputs.count>=2 else{return Array(repeating:0,count:inputs.count)}
        let last=inputs.count-1
        let h=(0..<last).map{inputs[$0+1]-inputs[$0]}
        let d=(0..<last).map{(outputs[$0+1]-outputs[$0])/h[$0]}
        if last==1 {return [d[0],d[0]]}
        func endpoint(_ a:Int,_ b:Int)->Double {
            let slope=d[a]+h[a]/(h[a]+h[b])*(d[a]-d[b])
            if slope*d[a]<=0 {return 0}
            return abs(slope)>3*abs(d[a]) ? 3*d[a]:slope
        }
        var tangent=Array(repeating:0.0,count:last+1)
        tangent[0]=endpoint(0,1)
        tangent[last]=endpoint(last-1,last-2)
        for i in 1..<last where d[i-1]*d[i]>0 {
            let a=2*h[i]+h[i-1],b=h[i]+h[i-1]*2
            tangent[i]=(a+b)/(a/d[i-1]+b/d[i])
        }
        return tangent
    }

    /// Bake ordinary samples for the editor, CPU, Metal and saved recipes.
    func smoothed(overrides:[Double:Double]=[:])->Self {
        guard inputs.count>2 || (inputs.count==2 && !overrides.isEmpty) else{return self}
        let last=inputs.count-1
        let automatic=automaticTangents()
        let tangent=inputs.indices.map{overrides[inputs[$0]] ?? automatic[$0]}
        var samples=Self(inputs:[],outputs:[])
        for i in 0..<last {
            samples.inputs.append(inputs[i]);samples.outputs.append(outputs[i])
            let dy=outputs[i+1]-outputs[i],width=inputs[i+1]-inputs[i]
            var m=tangent[i]*width,n=tangent[i+1]*width
            if overrides[inputs[i]] != nil {
                m=3*(BezierCurve.clamp(outputs[i]+m/3)-outputs[i])
            }
            if overrides[inputs[i+1]] != nil {
                n=3*(outputs[i+1]-BezierCurve.clamp(outputs[i+1]-n/3))
            }
            let b=3*dy-2*m-n,a=m+n-2*dy
            // Linear interpolation error <= max |f''| / (8 * steps²).
            // Keep it under 1/4096, using a single segment for straight lines.
            let curvature=max(abs(2*b),abs(6*a+2*b))
            guard curvature.isFinite,curvature>1.0/512 else{continue}
            let steps=Int(ceil(sqrt(curvature*512)))
            for j in 1..<steps {
                let t=Double(j)/Double(steps),x=inputs[i]+width*t
                guard x>samples.inputs.last!,x<inputs[i+1] else{continue}
                samples.inputs.append(x)
                samples.outputs.append(BezierCurve.clamp(outputs[i]+t*(m+t*(b+t*a))))
            }
        }
        samples.inputs.append(inputs[last]);samples.outputs.append(outputs[last])
        return samples
    }
}

/// Preset and legacy samples define the starting image, never hit targets.
/// Only the user's handles participate in selection and dragging.
/// Store the starting curve so deleting the last handle restores it exactly.
struct LuminanceEdits:Codable,Equatable {
    let base:LuminanceKnots
    var handles=LuminanceKnots(inputs:[],outputs:[])
    var explicitEndpoints:Bool?=nil
    var splineTangents:[Double:Double]?=nil
    enum SplineSide:CaseIterable {case incoming,outgoing}
    struct HandlePosition:Codable,Equatable {
        var fraction:Double
        var outputOffset:Double
        var valid:Bool {(0...1).contains(fraction) && (-1...1).contains(outputOffset)}
    }
    struct SplineHandles:Codable,Equatable {
        var incoming:HandlePosition?
        var outgoing:HandlePosition?
        subscript(side:SplineSide)->HandlePosition? {
            get {side == .incoming ? incoming:outgoing}
            set {
                switch side {
                case .incoming:incoming=newValue
                case .outgoing:outgoing=newValue
                }
            }
        }
    }
    var splineHandles:[Double:SplineHandles]?=nil
    var valid:Bool {
        base.inputs.count>=2 && base.valid && handles.valid &&
        (splineTangents ?? [:]).allSatisfy { handles.inputs.contains($0.key) && $0.value.isFinite && abs($0.value)<=1e9 } &&
        (splineHandles ?? [:]).allSatisfy { input,pair in
            handles.inputs.contains(input) && (pair.incoming?.valid ?? true) && (pair.outgoing?.valid ?? true)
        }
    }
    var editablePoints:LuminanceKnots {
        explicitEndpoints == true ? handles : withBoundaryPoints
    }
    private var withBoundaryPoints:LuminanceKnots {
        var points=handles
        if points.inputs.first != 0 {points.inputs.insert(0,at:0);points.outputs.insert(base.value(at:0),at:0)}
        if points.inputs.last != 1 {points.inputs.append(1);points.outputs.append(base.value(at:1))}
        return points
    }
    mutating func materializeEndpoints() {
        handles=editablePoints
        explicitEndpoints=true
    }
    mutating func remove(_ index:Int) {
        guard handles.inputs.indices.contains(index) else{return}
        resetSplineHandles(at:handles.inputs[index])
        handles.remove(at:index)
    }
    mutating func setTangent(_ slope:Double,at index:Int) {
        guard handles.inputs.indices.contains(index),slope.isFinite else{return}
        splineTangents=splineTangents ?? [:]
        splineTangents?[handles.inputs[index]]=max(-1e9,min(1e9,slope))
    }
    mutating func resetSplineHandles(at input:Double) {
        splineTangents?.removeValue(forKey:input)
        splineHandles?.removeValue(forKey:input)
        if splineHandles?.isEmpty==true {splineHandles=nil}
    }
    private func neighbor(of index:Int,side:SplineSide)->Int {
        side == .incoming ? index-1:index+1
    }
    mutating func moveSplineHandle(at index:Int,side:SplineSide,to position:CGPoint) {
        guard handles.inputs.indices.contains(index),position.x.isFinite,position.y.isFinite else{return}
        let input=handles.inputs[index],output=handles.outputs[index]
        let points=withBoundaryPoints
        guard let anchor=points.inputs.firstIndex(of:input) else{return}
        let adjacent=neighbor(of:anchor,side:side)
        guard points.inputs.indices.contains(adjacent) else{return}
        let span=points.inputs[adjacent]-input
        var pair=splineHandles?[input] ?? SplineHandles()
        pair[side]=HandlePosition(fraction:BezierCurve.clamp((position.x-input)/span),
                                  outputOffset:BezierCurve.clamp(position.y)-output)
        if splineHandles==nil {splineHandles=[:]}
        splineHandles?[input]=pair
    }
    private func referenceSpline(for anchors:LuminanceKnots)->LuminanceKnots? {
        guard base.inputs != base.outputs else{return nil}
        return LuminanceKnots(inputs:anchors.inputs,outputs:anchors.inputs.map{base.value(at:$0)}).smoothed()
    }
    private func controlPoint(_ anchors:LuminanceKnots,_ slopes:[Double],index:Int,side:SplineSide,
                              reference:LuminanceKnots?,forDisplay:Bool)->CGPoint {
        let input=anchors.inputs[index],output=anchors.outputs[index]
        let span=anchors.inputs[neighbor(of:index,side:side)]-input
        let custom=splineHandles?[input]?[side]
        let x=input+span*(custom?.fraction ?? 1.0/3)
        let correction=reference.map{base.value(at:x)-$0.value(at:x)} ?? 0
        if let custom {
            let displayed=BezierCurve.clamp(output+custom.outputOffset)
            return CGPoint(x:x,y:forDisplay ? displayed:displayed-correction)
        }
        let slope=splineTangents?[input] ?? slopes[index]
        let y=BezierCurve.clamp(output+(x-input)*slope)
        return CGPoint(x:x,y:forDisplay ? BezierCurve.clamp(y+correction):y)
    }
    func splineHandlePositions(at index:Int)->[(side:SplineSide,position:CGPoint)] {
        let points=editablePoints
        guard points.inputs.indices.contains(index) else{return []}
        let anchors=withBoundaryPoints
        guard let anchor=anchors.inputs.firstIndex(of:points.inputs[index]) else{return []}
        let slopes=anchors.automaticTangents(),reference=referenceSpline(for:anchors)
        return SplineSide.allCases.compactMap { side in
            guard anchors.inputs.indices.contains(neighbor(of:anchor,side:side)) else{return nil}
            let position=controlPoint(anchors,slopes,index:anchor,side:side,reference:reference,forDisplay:true)
            return (side,position)
        }
    }
    private func bezierSamples(_ anchors:LuminanceKnots,reference:LuminanceKnots?)->LuminanceKnots {
        let slopes=anchors.automaticTangents()
        let controls=(0..<(anchors.inputs.count-1)).map { index in
            let start=anchors.inputs[index],width=anchors.inputs[index+1]-start
            let first=controlPoint(anchors,slopes,index:index,side:.outgoing,reference:reference,forDisplay:false)
            let second=controlPoint(anchors,slopes,index:index+1,side:.incoming,reference:reference,forDisplay:false)
            return [(first.x-start)/width,first.y,(second.x-start)/width,second.y]
        }
        let curve=BezierCurve(x:anchors.inputs,y:anchors.outputs,handles:controls)
        let (x,y)=curve.baked(tolerance:1.0/4096)
        return LuminanceKnots(inputs:x,outputs:y)
    }
    mutating func move(_ index:Int,input:Double?=nil,output:Double) {
        guard handles.inputs.indices.contains(index) else{return}
        if let input=input {
            let oldInput=handles.inputs[index]
            let lo=index==0 ? 0:handles.inputs[index-1]+1e-9
            let hi=index==handles.inputs.count-1 ? 1:handles.inputs[index+1]-1e-9
            if lo<=hi {handles.inputs[index]=max(lo,min(hi,input))}
            if let tangent=splineTangents?.removeValue(forKey:oldInput) {
                splineTangents?[handles.inputs[index]]=tangent
            }
            if let pair=splineHandles?.removeValue(forKey:oldInput) {
                splineHandles?[handles.inputs[index]]=pair
            }
        }
        handles.outputs[index]=BezierCurve.clamp(output)
    }
    var rendered:LuminanceKnots {
        guard !handles.inputs.isEmpty else{return base}
        let overrides=splineTangents ?? [:]
        let hasPositionedHandles=splineHandles?.isEmpty==false
        if !hasPositionedHandles,overrides.isEmpty,handles.inputs.allSatisfy({$0==0 || $0==1}),
           zip(handles.inputs,handles.outputs).allSatisfy({base.value(at:$0.0)==$0.1}) {return base}
        if !hasPositionedHandles {
            if base.inputs==base.outputs {return withBoundaryPoints.smoothed(overrides:overrides)}
            if overrides.isEmpty {return linearSamples.smoothed()}
        }

        // Preserve the learned profile’s fine detail underneath the editable spline.
        let anchors=withBoundaryPoints
        let reference=referenceSpline(for:anchors)
        let spline=hasPositionedHandles ? bezierSamples(anchors,reference:reference):anchors.smoothed(overrides:overrides)
        guard let reference else{return spline}
        var inputs=Set(spline.inputs)
        inputs.formUnion(base.inputs)
        inputs.formUnion(reference.inputs)
        let ordered=inputs.sorted()
        return LuminanceKnots(inputs:ordered,outputs:ordered.map {
            BezierCurve.clamp(spline.value(at:$0)+base.value(at:$0)-reference.value(at:$0))
        })
    }
    /// Interpolate the offset from the starting curve between successive
    /// handles. The renderer still consumes ordinary, strictly ordered knots.
    var linearSamples:LuminanceKnots {
        guard !handles.inputs.isEmpty else{return base}
        var offsets=handles
        for i in offsets.inputs.indices {
            offsets.outputs[i]-=base.value(at:offsets.inputs[i])
        }
        if offsets.inputs.first!>0 {offsets.inputs.insert(0,at:0);offsets.outputs.insert(0,at:0)}
        if offsets.inputs.last!<1 {offsets.inputs.append(1);offsets.outputs.append(0)}
        var result=LuminanceKnots(inputs:[],outputs:[])
        var j=0
        func appendHandle() {
            result.inputs.append(handles.inputs[j]);result.outputs.append(handles.outputs[j]);j+=1
        }
        for (x,y) in zip(base.inputs,base.outputs) {
            while j<handles.inputs.count && handles.inputs[j]<x {appendHandle()}
            if j<handles.inputs.count && handles.inputs[j]==x {appendHandle();continue}
            result.inputs.append(x)
            result.outputs.append(BezierCurve.clamp(y+offsets.value(at:x)))
        }
        while j<handles.inputs.count {appendHandle()}
        return result
    }
}

struct LearnedBaseline: Decodable, Identifiable {
    var id:String { "baseline" }
    let toneIn:[Double],toneOut:[Double],coefficients:[[Double]]
    enum CodingKeys:String,CodingKey {
        case toneIn="tone_in",toneOut="tone_out",coefficients="color_coefficients"
    }
    func forProfile(defaultProfile:Bool) -> LearnedBaseline {
        defaultProfile ? LearnedBaseline(toneIn:toneIn,toneOut:toneIn,coefficients:Array(repeating:[0.0,0.0,0.0],count:13)) : self
    }
    static func load() throws -> LearnedBaseline {
        guard let url=Bundle.main.url(forResource:"manual-look-v1-experimental",withExtension:"json") else { throw CocoaError(.fileNoSuchFile) }
        let data=try Data(contentsOf:url)
        return try JSONDecoder().decode(Self.self,from:data)
    }
}


// Row and output order shared by the Curves editor and embedded Studio recipes.
enum RGBCoefficients {
    static let terms=["Constant","Luminance","Luminance²","Red − L","Green − L","Blue − L","(Red − L) × L","(Green − L) × L","(Blue − L) × L","(Red − L)²","(Green − L)²","(Blue − L)²","(Red − L) × (Blue − L)"]
    static let shortTerms=["1","L","L²","R−L","G−L","B−L","RL","GL","BL","R²","G²","B²","RB"]
    static let channels=["Red","Green","Blue"]
}

// Layout policy is independent of the editable graph state. Narrow panels
// label fewer RGB features without changing graph geometry.
enum CurvePanelLayout {
    static func horizontalTicks(luminance:Bool,width:Double)->[Int] {
        if luminance {return Array(0...4)}
        return width>=430 ? Array(0...12):[0,3,6,9,12]
    }
}


/// A second click on the active editing mode hides the whole sidebar.
enum EditorSidebarMode:Hashable {
    case curves,hdr,edit,info,hidden
    func toggling(_ requested:Self)->Self {self==requested ? .hidden:requested}
    // Browsing temporarily masks the selection without changing the editor preference.
    func displayed(browsingSources:Bool)->Self {browsingSources ? .hidden:self}
    var isVisible:Bool {self != .hidden}
}

// A single sidebar width applies to all editing modes. Resizing the window
// temporarily constrains the visible width without discarding the preference.
enum EditorPanelSizing {
    static let initial=340.0
    static let dividerWidth=3.0
    static func viewerTrailingPadding(sidebarVisible:Bool,presentation:Bool)->Double {
        presentation ? 0 : (sidebarVisible ? 2 : 12)
    }
    static let minimumPreviewWidth=320.0
    // Crop and presentation only suppress visibility; they do not change
    // the user's panel or scope selection.
    static func isVisible(editor:Bool,cropping:Bool,presentation:Bool)->Bool {
        editor && !cropping && !presentation
    }
    static func clamped(_ width:Double,available:Double)->Double {
        let maximum=max(initial,available-minimumPreviewWidth-dividerWidth)
        return min(maximum,max(initial,width.isFinite ? width:initial))
    }
    static func resized(from width:Double,horizontalDrag:Double,available:Double)->Double {
        clamped(width-horizontalDrag,available:available)
    }
}
