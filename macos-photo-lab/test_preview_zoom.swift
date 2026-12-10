import AppKit

@main struct PreviewZoomTests {
    static func main() {
        let pixels=CGSize(width:1440,height:960)
        let viewport=CGSize(width:600,height:500)
        var g=PreviewZoomGeometry()
        func frame()->CGRect {g.frame(pixels:pixels,viewport:viewport,backing:2)}
        func close(_ a:CGFloat,_ b:CGFloat) {precondition(abs(a-b)<0.0001)}
        close(frame().width,600);close(frame().height,400);close(frame().minY,50)
        g.select(.actual);close(frame().width,720);close(frame().minY,10)
        g.select(.multiple(2));close(frame().width,1440);close(frame().height,960)
        for factor in 2...8 {
            g.select(.multiple(factor))
            close(frame().width,720*CGFloat(factor))
            close(frame().height,480*CGFloat(factor))
        }
        g.select(.multiple(2))
        g.pan(by:CGSize(width:10000,height:-10000),pixels:pixels,viewport:viewport,backing:2)
        close(frame().minX,0);close(frame().maxY,500)
        g.select(.multiple(2))
        let anchor=CGPoint(x:220,y:170)
        let before=frame()
        g.zoom(by:1.5,at:anchor,pixels:pixels,viewport:viewport,backing:2)
        let after=frame()
        close((anchor.x-before.minX)/before.width,(anchor.x-after.minX)/after.width)
        close((anchor.y-before.minY)/before.height,(anchor.y-after.minY)/after.height)
        g.select(.fit)
        close(frame().width,600)
        let resized=g.frame(pixels:pixels,viewport:CGSize(width:300,height:500),backing:2)
        close(resized.width,300);close(resized.height,200)
        let image=NSImage(size:CGSize(width:100,height:80)),reference=NSImage(size:CGSize(width:100,height:80))
        let id=UUID(),controller=PreviewZoomController()
        let preview=ZoomablePreview(image:image,reference:reference,hdr:true,source:id,controller:controller)
        precondition(preview==ZoomablePreview(image:image,reference:reference,hdr:true,source:id,controller:controller))
        precondition(preview != ZoomablePreview(image:image,reference:reference,hdr:false,source:id,controller:controller))
        precondition(preview != ZoomablePreview(image:NSImage(size:image.size),reference:reference,hdr:true,source:id,controller:controller))
        precondition(preview != ZoomablePreview(image:image,reference:reference,hdr:true,source:UUID(),controller:controller))
        precondition(preview != ZoomablePreview(image:image,reference:reference,hdr:true,source:id,controller:controller,mode:.encoded))
        print("Fit, actual pixel size, 2×–8×, anchored zoom, bounded pan and stable preview identity verified")
    }
}
