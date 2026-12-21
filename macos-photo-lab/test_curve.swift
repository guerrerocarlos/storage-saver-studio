import Foundation
@main struct CurveTests {
    static func main() {
        let canonical=LearnedBaseline(toneIn:[0,0.2,1],toneOut:[0,0.45,1],coefficients:Array(repeating:[0.1,0.2,0.3],count:13))
        for useDefault in [false,true,false,true] {
            let graph=canonical.forProfile(defaultProfile:useDefault)
            precondition(graph.toneIn == canonical.toneIn)
            precondition(graph.toneOut == (useDefault ? canonical.toneIn:canonical.toneOut))
            precondition(graph.coefficients == (useDefault ? Array(repeating:[0.0,0.0,0.0],count:13):canonical.coefficients))
        }
        print("Repeated learned/default baseline switching verified")
        let size=CGSize(width:300,height:200)
        for log in [false,true] {
            let base=LuminanceKnots(inputs:canonical.toneIn,outputs:canonical.toneOut)
            var edits=LuminanceEdits(base:base)
            precondition(edits.handles.inputs.isEmpty && edits.rendered==base)
            let click=CGPoint(x:150,y:40)
            guard let added=edits.handles.press(click,size:size,log:log) else{fatalError("No new handle")}
            precondition(added==0 && edits.handles.outputs==[0.8])
            precondition(abs(LuminanceKnots.scale(edits.handles.inputs[added],log:log)-0.5)<1e-9)
            precondition(edits.handles.press(CGPoint(x:154,y:43),size:size,log:log)==added)
            precondition(edits.handles.press(CGPoint(x:150,y:110),size:size,log:log)==added)
            precondition(edits.handles.inputs.count==1)
            edits.move(added,input:0.2,output:0.3)
            precondition(edits.rendered.valid && edits.rendered.inputs.contains(0.2))
            precondition(edits.rendered.value(at:0.2)==0.3)
            edits.move(added,input:0.8,output:0.72)
            precondition(edits.rendered.valid && edits.rendered.value(at:0.8)==0.72)
            precondition(edits.handles.press(CGPoint(x:0,y:100),size:size,log:log)==0)
            precondition(edits.rendered.valid && edits.rendered.outputs[0]==0.5)
            edits.move(1,output:0.95)
            precondition(edits.handles.outputs[0]==0.5 && edits.base==base)
            edits.handles.remove(at:0);edits.handles.remove(at:0)
            precondition(edits.handles.inputs.isEmpty && edits.rendered==base)
        }
        print("Free movement across preset samples, independent points and exact restoration verified")
        for base in [LuminanceKnots(inputs:[0,0.2,1],outputs:[0,0.2,1]),
                     LuminanceKnots(inputs:[0,0.2,1],outputs:[0,0.45,0.98])] {
            var edits=LuminanceEdits(base:base)
            precondition(edits.editablePoints.inputs==[0,1] && edits.rendered==base)
            edits.materializeEndpoints()
            precondition(edits.rendered==base)
            edits.setTangent(0,at:0)
            precondition(edits.rendered.valid && edits.rendered != base)
            precondition(edits.rendered.outputs.first==base.outputs.first)
            precondition(edits.rendered.outputs.last==base.outputs.last)
            precondition(edits.rendered.inputs.count<512)
            let data=try! JSONEncoder().encode(edits)
            let restored=try! JSONDecoder().decode(LuminanceEdits.self,from:data)
            precondition(restored==edits && restored.rendered==edits.rendered)
            edits.remove(0)
            precondition(edits.editablePoints.inputs==[1] && edits.rendered==base)
            edits.remove(0)
            precondition(edits.editablePoints.inputs.isEmpty && edits.rendered==base)
        }
        print("Default endpoint dots, spline edits, persistence and deletion verified")
        let identity=LuminanceKnots(inputs:[0,1],outputs:[0,1])
        var freeSpline=LuminanceEdits(base:identity)
        let start=freeSpline.splineHandlePositions(at:0).first!
        let end=freeSpline.splineHandlePositions(at:1).first!
        precondition(start.side == .outgoing && end.side == .incoming)
        precondition(abs(start.position.x-1.0/3)<1e-12 && abs(start.position.y-start.position.x)<1e-12)
        precondition(abs(end.position.x-2.0/3)<1e-12 && abs(end.position.y-end.position.x)<1e-12)
        freeSpline.materializeEndpoints()
        freeSpline.moveSplineHandle(at:0,side:.outgoing,to:CGPoint(x:0.8,y:0.25))
        let moved=freeSpline.splineHandlePositions(at:0).first!.position
        precondition(abs(moved.x-0.8)<1e-12 && abs(moved.y-0.25)<1e-12)
        let unchangedEnd=freeSpline.splineHandlePositions(at:1).first!.position
        precondition(unchangedEnd.x==end.position.x && unchangedEnd.y==end.position.y)
        let firstShape=freeSpline.rendered
        freeSpline.moveSplineHandle(at:0,side:.outgoing,to:CGPoint(x:0.4,y:0.25))
        precondition(freeSpline.rendered.valid && abs(freeSpline.rendered.value(at:0.5)-firstShape.value(at:0.5))>0.02)
        let saved=try! JSONEncoder().encode(freeSpline)
        precondition(try! JSONDecoder().decode(LuminanceEdits.self,from:saved)==freeSpline)
        freeSpline.move(0,input:0.1,output:0.1)
        precondition(freeSpline.valid && freeSpline.splineHandles?[0.1]?.outgoing != nil)
        freeSpline.remove(0)
        precondition(freeSpline.valid && freeSpline.splineHandles==nil && freeSpline.rendered==identity)

        let learned=LuminanceKnots(inputs:[0,0.2,1],outputs:[0,0.45,0.98])
        var learnedSpline=LuminanceEdits(base:learned)
        for index in 0...1 {
            let control=learnedSpline.splineHandlePositions(at:index).first!.position
            precondition(abs(control.y-learned.value(at:control.x))<1e-12)
        }
        learnedSpline.materializeEndpoints()
        learnedSpline.moveSplineHandle(at:1,side:.incoming,to:CGPoint(x:0.2,y:0.65))
        let movedLearned=learnedSpline.splineHandlePositions(at:1).first!.position
        precondition(abs(movedLearned.x-0.2)<1e-12 && abs(movedLearned.y-0.65)<1e-12)
        precondition(learnedSpline.rendered.valid && learnedSpline.rendered != learned)
        print("Initial handle alignment, free two-axis placement and saved spline controls verified")
        var curve=BezierCurve(x:[0,0.4,1],y:[0,0.5,1],handles:[[0.2,0.05,0.75,0.9],[0.1,0.55,0.8,0.95]])
        let original=curve
        precondition(curve.insert(at:0.23) != nil)
        precondition(curve.x.count==4 && curve.handles.count==3)
        var maxSplit=0.0
        for i in 0...1000 {
            let x=Double(i)/1000
            maxSplit=max(maxSplit,abs(curve.value(x)-original.value(x)))
        }
        precondition(maxSplit<1e-8,"Inserting a new Bézier anchor changed the curve")
        let (xs,ys)=curve.baked()
        precondition(zip(xs,xs.dropFirst()).allSatisfy{$0<$1})
        var maxBake=0.0
        for i in 0...1000 {
            let x=Double(i)/1000
            let j=min(xs.count-2,max(0,(xs.firstIndex(where:{$0>x}) ?? xs.count-1)-1))
            let t=(x-xs[j])/(xs[j+1]-xs[j])
            let direct=ys[j]+(ys[j+1]-ys[j])*t
            maxBake=max(maxBake,abs(direct-curve.value(x)))
        }
        precondition(maxBake<0.001,"Baked direct points deviate excessively")
        let neutral=LuminanceKnots(inputs:[0,0.2,0.4,0.6,1],outputs:[0,0.2,0.4,0.6,1])
        let edit=LuminanceEdits(base:neutral,handles:LuminanceKnots(inputs:[0.5],outputs:[0.75]))
        let smooth=edit.rendered
        precondition(smooth.valid && smooth.value(at:0.5)==0.75)
        precondition(abs(smooth.value(at:0.25)-0.453125)<0.00025)
        precondition(abs(smooth.value(at:0.75)-0.921875)<0.00025)
        precondition(abs(edit.linearSamples.value(at:0.25)-0.375)<1e-12)
        let extrema=LuminanceKnots(inputs:[0,0.0001,0.25,0.5,0.99,1],outputs:[0.1,0.85,0.2,0.2,0.9,0.8])
        let soft=extrema.smoothed()
        precondition(soft.valid)
        for i in 1..<extrema.inputs.count {
            let x=extrema.inputs[i-1],end=extrema.inputs[i]
            let y=extrema.outputs[i-1],v=extrema.outputs[i]
            precondition(soft.value(at:x)==y && soft.value(at:end)==v)
            for j in 0..<100 {
                let n=soft.value(at:x+(end-x)*Double(j)/100)
                precondition(n>=min(y,v)-1e-12 && n<=max(y,v)+1e-12)
            }
        }
        print("Smooth interpolation across identity samples, extrema, flat regions and shadows verified")
        precondition(CurvePanelLayout.horizontalTicks(luminance:false,width:340)==[0,3,6,9,12])
        precondition(CurvePanelLayout.horizontalTicks(luminance:false,width:500).count==13)
        precondition(CurvePanelLayout.horizontalTicks(luminance:true,width:340)==[0,1,2,3,4])
        precondition(EditorPanelSizing.clamped(EditorPanelSizing.initial,available:1440)==340)
        let expanded=EditorPanelSizing.resized(from:340,horizontalDrag:-200,available:1440)
        precondition(expanded==540)
        precondition(EditorPanelSizing.resized(from:expanded,horizontalDrag:300,available:1440)==340)
        precondition(EditorPanelSizing.dividerWidth==3)
        precondition(EditorPanelSizing.viewerTrailingPadding(sidebarVisible:true,presentation:false)==2)
        precondition(EditorPanelSizing.viewerTrailingPadding(sidebarVisible:false,presentation:false)==12)
        precondition(EditorPanelSizing.viewerTrailingPadding(sidebarVisible:false,presentation:true)==0)
        precondition(EditorPanelSizing.clamped(900,available:1100)==777)
        precondition(EditorPanelSizing.clamped(900,available:1440)==900)
        precondition(EditorPanelSizing.clamped(.nan,available:1440)==340)
        for choice in [EditorSidebarMode.curves,.hdr,.edit,.info,.hidden] {
            precondition(choice.displayed(browsingSources:true) == .hidden)
            precondition(choice.displayed(browsingSources:false) == choice)
        }
        // Any active pill can be deselected; no separate None pill is needed.
        for active in [EditorSidebarMode.curves,.hdr,.edit,.info] {
            precondition(active.toggling(active) == .hidden)
            precondition(!active.toggling(active).isVisible)
            precondition(EditorSidebarMode.hidden.toggling(active)==active)
            for other in [EditorSidebarMode.curves,.hdr,.edit,.info] where other != active {
                precondition(active.toggling(other)==other && active.toggling(other).isVisible)
            }
        }
        for editor in [false,true] {
            let prior=EditorPanelSizing.isVisible(editor:editor,cropping:false,presentation:false)
            precondition(prior==editor,"Deselecting the active pane must hide the full panel even with a scope selected")
            precondition(!EditorPanelSizing.isVisible(editor:editor,cropping:true,presentation:false))
            precondition(EditorPanelSizing.isVisible(editor:editor,cropping:false,presentation:false)==prior)
            precondition(!EditorPanelSizing.isVisible(editor:editor,cropping:false,presentation:true))
        }
        print("Toggleable sidebar modes, grid restoration, manual resize, crop visibility restoration and window constraints verified")
        print("Bézier insertion error \(maxSplit), direct bake error \(maxBake), \(xs.count) direct knots")
    }
}
