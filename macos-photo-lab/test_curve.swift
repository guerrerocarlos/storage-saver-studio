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
            var knots=LuminanceKnots(inputs:[0,0.2,1],outputs:[0,0.45,1])
            let click=CGPoint(x:150,y:40)
            guard let added=knots.press(click,size:size,log:log) else{fatalError("No new handle")}
            precondition(knots.inputs.count==4 && knots.outputs[added]==0.8)
            precondition(abs(LuminanceKnots.scale(knots.inputs[added],log:log)-0.5)<1e-9)
            precondition(zip(knots.inputs,knots.inputs.dropFirst()).allSatisfy{$0<$1})
            precondition(knots.press(CGPoint(x:154,y:43),size:size,log:log)==added)
            precondition(knots.press(CGPoint(x:150,y:110),size:size,log:log)==added)
            precondition(knots.inputs.count==4)
            knots.outputs=NeighborInfluence.moveCurve(knots.outputs,index:added,to:0.3,amount:0)
            precondition(knots.hit(CGPoint(x:150,y:140),size:size,log:log)==added)
            knots.remove(at:0);knots.remove(at:3)
            precondition(knots.inputs.count==4)
            knots.remove(at:added)
            precondition(knots.inputs==canonical.toneIn && knots.outputs==canonical.toneOut)
        }
        print("Direct click insertion, hit testing, drag ownership, endpoint protection and removal verified on both scales")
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
        let values=[0.2,0.2,0.2,0.2,0.2,0.2,0.2,0.2,0.2]
        let unchanged=NeighborInfluence.moveCurve(values,index:4,to:0.5,amount:0)
        precondition(unchanged[3]==0.2 && unchanged[4]==0.5)
        let spread=NeighborInfluence.moveCurve(values,index:4,to:0.5,amount:0.8)
        precondition(spread[3]>spread[2] && spread[2]>spread[1] && spread[4]==0.5)
        let down=NeighborInfluence.moveCurve(values,index:4,to:0,amount:1)
        precondition(down.allSatisfy{(0...1).contains($0)} && down[3]<0.2)
        print("Neighbor influence verified")
        precondition(CurvePanelLayout.stackedLuminanceControls(width:400))
        precondition(!CurvePanelLayout.stackedLuminanceControls(width:600))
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
        // Any active pill can be deselected; no separate None pill is needed.
        for active in [EditorSidebarMode.curves,.hdr,.edit] {
            precondition(active.toggling(active) == .hidden)
            precondition(!active.toggling(active).isVisible)
            precondition(EditorSidebarMode.hidden.toggling(active)==active)
            for other in [EditorSidebarMode.curves,.hdr,.edit] where other != active {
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
        print("Toggleable sidebar modes, manual resize, crop visibility restoration and window constraints verified")
        print("Bézier insertion error \(maxSplit), direct bake error \(maxBake), \(xs.count) direct knots")
    }
}
