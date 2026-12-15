import AppKit
import QuartzCore

@main struct CropCanvasTests {
    @MainActor static func main() {
        _=NSApplication.shared
        let image=NSImage(size:NSSize(width:600,height:400),flipped:false){rect in
            NSColor.blue.setFill();rect.fill()
            NSColor.red.setFill();CGRect(x:0,y:200,width:600,height:200).fill()
            return true
        }
        var start=CropSettings()
        start.setRect(CGRect(x:0.2,y:0.2,width:0.5,height:0.5))
        let canvas=NativeCropCanvas(frame:CGRect(x:0,y:0,width:600,height:400))
        canvas.configure(image:image,sourceSize:image.size,crop:start,grid:true,rotating:false)
        guard let viewport=canvas.layer?.sublayers?.first,let photo=viewport.sublayers?.first,
              let cached=photo.contents else{preconditionFailure("No cached photo")}
        let session=CropDraftSession()
        session.commit(start);session.canvas=canvas
        var publications:[CropSettings]=[],commits:[CropSettings]=[],freeChanges=0
        canvas.onLiveCropChange={publications.append($0);session.live.update($0)}
        canvas.onCropChange={commits.append($0);session.commit($0)}
        canvas.onFreeResize={freeChanges+=1}
        precondition(CropKeyCommands.isApply(keyCode:36,modifiers:[],editingText:false))
        precondition(CropKeyCommands.isApply(keyCode:76,modifiers:[.numericPad],editingText:false))
        precondition(!CropKeyCommands.isApply(keyCode:36,modifiers:[.command],editingText:false))
        precondition(!CropKeyCommands.isApply(keyCode:36,modifiers:[],editingText:true))
        canvas.beginDrag(at:CGPoint(x:0.7,y:0.7),shiftHeld:false)
        let time=ProcessInfo.processInfo.systemUptime
        for i in 1...120 {
            let delta=Double(i)/1200
            canvas.dragTo(CGPoint(x:0.7+delta,y:0.7+delta),shiftHeld:false)
        }
        let elapsed=ProcessInfo.processInfo.systemUptime-time
        precondition(abs(canvas.currentCrop.width/canvas.currentCrop.height-1)<1e-8)
        precondition(canvas.currentCrop.width>start.width)
        // When the pointer pauses mid-drag, the coalesced resolution data
        // still reaches SwiftUI without waiting for mouse-up.
        RunLoop.current.run(until:Date().addingTimeInterval(0.09))
        precondition(publications.last==canvas.currentCrop && session.live.crop==canvas.currentCrop)
        precondition(commits.isEmpty && session.draft==start,"The editor draft must not update while dragging")
        // A stale SwiftUI binding update must not rewind the native overlay.
        let intermediate=canvas.currentCrop
        canvas.configure(image:image,sourceSize:image.size,crop:start,grid:true,rotating:false)
        precondition(canvas.currentCrop==intermediate)
        canvas.dragTo(CGPoint(x:0.87,y:0.81),shiftHeld:true)
        let free=canvas.currentCrop.width/canvas.currentCrop.height
        precondition(abs(free-1)>0.01)
        canvas.dragTo(CGPoint(x:0.9,y:0.84),shiftHeld:false)
        precondition(abs(canvas.currentCrop.width/canvas.currentCrop.height-free)<1e-8)
        // Return/Enter can read the precise native state even before the
        // throttled live dimensions or the mouse-up commit are delivered.
        precondition(session.currentCrop==canvas.currentCrop && session.draft==start)
        canvas.endDrag()
        precondition(publications.last==canvas.currentCrop && freeChanges==1)
        precondition(commits==[canvas.currentCrop] && session.draft==canvas.currentCrop)
        precondition(publications.count<12,"Pointer events should not publish every geometry update")
        precondition((photo.contents as AnyObject?) === (cached as AnyObject),"Photo must not be decoded or replaced during crop dragging")
        precondition(canvas.layer?.sublayers?.count==33)
        precondition(canvas.layer?.sublayers?.contains(where:{$0 is CAShapeLayer})==false)
        // Outer black canvas rotates the existing crop, not its rectangle.
        let beforeRotation=canvas.currentCrop
        let imageFrame=canvas.imageFrame
        precondition(viewport.frame==imageFrame && viewport.masksToBounds)
        precondition(imageFrame.minX>=CropCanvasLayout.rotationMargin && imageFrame.minY>=CropCanvasLayout.rotationMargin)
        let oldTransform=photo.affineTransform()
        let oldCommits=commits.count
        let oldPublications=publications.count
        let oldFreeChanges=freeChanges
        let radius=imageFrame.width/2+25
        func pointer(_ degrees:Double)->CGPoint {
            let radians=CGFloat(degrees)*CGFloat.pi/180
            return CGPoint(x:0.5+cos(radians)*radius/imageFrame.width,y:0.5+sin(radians)*radius/imageFrame.height)
        }
        canvas.beginDrag(at:pointer(0),shiftHeld:false)
        precondition(canvas.layer!.sublayers![5..<21].allSatisfy{!$0.isHidden})
        for i in 1...120 {canvas.dragTo(pointer(Double(i)/4),shiftHeld:false)}
        precondition(abs(canvas.currentCrop.angle-30)<1e-8 && canvas.currentCrop.rect==beforeRotation.rect)
        precondition(photo.affineTransform() != oldTransform)
        precondition(commits.count==oldCommits && session.currentCrop==canvas.currentCrop)
        RunLoop.current.run(until:Date().addingTimeInterval(0.09))
        precondition(session.live.crop==canvas.currentCrop)
        canvas.configure(image:image,sourceSize:image.size,crop:beforeRotation,grid:true,rotating:false)
        precondition(abs(canvas.currentCrop.angle-30)<1e-8)
        canvas.dragTo(pointer(70),shiftHeld:true)
        precondition(canvas.currentCrop.angle == 45 && canvas.currentCrop.rect==beforeRotation.rect)
        canvas.dragTo(pointer(65),shiftHeld:false)
        precondition(abs(canvas.currentCrop.angle-40)<1e-8)
        canvas.endDrag()
        precondition(commits.count==oldCommits+1 && commits.last==canvas.currentCrop && session.draft==canvas.currentCrop)
        precondition(publications.count-oldPublications<12 && freeChanges==oldFreeChanges)
        precondition((photo.contents as AnyObject?) === (cached as AnyObject),"Rotation must reuse the cached photo")
        precondition(viewport.frame==imageFrame)
        precondition(canvas.layer!.sublayers![5..<21].filter{!$0.isHidden}.count==4)
        // Exercise the actual AppKit mouse path and local-to-image conversion
        // on a full-frame crop. The wide black area remains black after turns.
        let eventCanvas=NativeCropCanvas(frame:CGRect(x:0,y:0,width:800,height:500))
        let window=NSWindow(contentRect:eventCanvas.frame,styleMask:[.titled],backing:.buffered,defer:false)
        window.contentView=eventCanvas
        eventCanvas.configure(image:image,sourceSize:image.size,crop:.identity,grid:true,rotating:false)
        let f=eventCanvas.imageFrame
        let marginStart=CGPoint(x:f.maxX+27,y:f.midY)
        let marginEnd=CGPoint(x:f.midX+cos(Double.pi/12)*(f.width/2+27),y:f.midY+sin(Double.pi/12)*(f.width/2+27))
        func event(_ type:NSEvent.EventType,_ point:CGPoint)->NSEvent {
            NSEvent.mouseEvent(with:type,location:eventCanvas.convert(point,to:nil),modifierFlags:[],timestamp:0,
                windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
        }
        let handles:[(CGPoint,NSCursor.FrameResizePosition)] = [
            (CGPoint(x:f.minX,y:f.minY),.topLeft), (CGPoint(x:f.midX,y:f.minY),.top),
            (CGPoint(x:f.maxX,y:f.minY),.topRight), (CGPoint(x:f.minX,y:f.midY),.left),
            (CGPoint(x:f.maxX,y:f.midY),.right), (CGPoint(x:f.minX,y:f.maxY),.bottomLeft),
            (CGPoint(x:f.midX,y:f.maxY),.bottom), (CGPoint(x:f.maxX,y:f.maxY),.bottomRight)
        ]
        for (point,position) in handles {
            eventCanvas.mouseMoved(with:event(.mouseMoved,point))
            precondition(NSCursor.current == .frameResize(position:position,directions:.all))
        }
        let outside=CGPoint(x:-10,y:-10)
        let (topLeft,position)=handles[0]
        eventCanvas.mouseDown(with:event(.leftMouseDown,topLeft))
        eventCanvas.mouseDragged(with:event(.leftMouseDragged,outside))
        precondition(NSCursor.current == .frameResize(position:position,directions:.all))
        eventCanvas.mouseUp(with:event(.leftMouseUp,outside))
        precondition(NSCursor.current == .arrow)
        eventCanvas.configure(image:image,sourceSize:image.size,crop:.identity,grid:true,rotating:false)

        eventCanvas.mouseDown(with:event(.leftMouseDown,marginStart))
        eventCanvas.mouseDragged(with:event(.leftMouseDragged,marginEnd))
        eventCanvas.mouseUp(with:event(.leftMouseUp,marginEnd))
        precondition(abs(eventCanvas.currentCrop.angle-15)<1e-8 && eventCanvas.currentCrop.rect==CropSettings.identity.rect)
        // Rasterize the native layer tree: the corner must stay black even
        // when the transformed photo extends beyond the fitted viewport.
        let ctx=CGContext(data:nil,width:800,height:500,bitsPerComponent:8,bytesPerRow:3200,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        eventCanvas.layer!.render(in:ctx)
        let bmp=NSBitmapImageRep(cgImage:ctx.makeImage()!)
        let corner=bmp.colorAt(x:4,y:4)!.usingColorSpace(.deviceRGB)!
        precondition(corner.redComponent<0.01 && corner.greenComponent<0.01 && corner.blueComponent<0.01)
        // The clipped viewport must not flip the original transform. Compare
        // pixels well inside it against the former direct photo-layer layout.
        let expectedRoot=CALayer()
        expectedRoot.bounds=eventCanvas.bounds;expectedRoot.isGeometryFlipped=true
        let expectedPhoto=CALayer()
        let actualPhoto=eventCanvas.layer!.sublayers!.first!.sublayers!.first!
        expectedPhoto.contents=actualPhoto.contents;expectedPhoto.bounds=actualPhoto.bounds
        expectedPhoto.position=CGPoint(x:f.midX,y:f.midY)
        expectedPhoto.setAffineTransform(actualPhoto.affineTransform())
        expectedRoot.addSublayer(expectedPhoto)
        let expectedCtx=CGContext(data:nil,width:800,height:500,bitsPerComponent:8,bytesPerRow:3200,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        expectedRoot.render(in:expectedCtx)
        let expectedBitmap=NSBitmapImageRep(cgImage:expectedCtx.makeImage()!)
        for (x,y) in [(350,100),(450,400),(225,160),(575,340)] {
            let a=bmp.colorAt(x:x,y:y)!.usingColorSpace(.deviceRGB)!
            let b=expectedBitmap.colorAt(x:x,y:y)!.usingColorSpace(.deviceRGB)!
            precondition(max(b.redComponent,b.blueComponent)>0.5)
            precondition(abs(a.redComponent-b.redComponent)<0.05 && abs(a.blueComponent-b.blueComponent)<0.05,
                         "The added clipping layer must preserve the original photo orientation")
        }
        // The source is red above blue. A clockwise rotation puts blue
        // on the left and red on the right along the canvas centerline.
        for (angle, turns, leftIsBlue) in [(15.0,0,true),(-15.0,0,false),(0.0,1,true),(0.0,3,false)] {
            var crop=CropSettings()
            crop.angle=angle
            crop.quarterTurns=turns
            eventCanvas.configure(image:image,sourceSize:image.size,crop:crop,grid:false,rotating:false)
            ctx.clear(eventCanvas.bounds)
            eventCanvas.layer!.render(in:ctx)
            let rotated=NSBitmapImageRep(cgImage:ctx.makeImage()!)
            let left=rotated.colorAt(x:320,y:250)!.usingColorSpace(.deviceRGB)!
            let right=rotated.colorAt(x:480,y:250)!.usingColorSpace(.deviceRGB)!
            let matches=leftIsBlue ? left.blueComponent>0.9 && right.redComponent>0.9
                                  : left.redComponent>0.9 && right.blueComponent>0.9
            precondition(matches,"Crop editor must show the same direction as the applied crop")
        }
        window.close()
        print("Black-margin rotation, immediate cached-photo transform, exact angle, dense grid and coalesced commit verified")
        print("120 immediate guide updates in \(Int(elapsed*1000)) ms; \(publications.count) isolated readout updates, one draft commit, exact Enter crop and cached photo verified")
    }
}
