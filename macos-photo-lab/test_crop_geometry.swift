import Foundation
import CoreGraphics

@main struct CropGeometryTests {
    static func main() throws {
        func close(_ a:Double,_ b:Double) {precondition(abs(a-b)<1e-8,"\(a) != \(b)")}
        var crop=CropSettings()
        precondition(crop.isIdentity && crop.nativeDimensions(width:6000,height:4000)==(6000,4000))
        crop.setRect(CGRect(x:0.2,y:0.25,width:0.5,height:0.5))
        precondition(crop.nativeDimensions(width:6000,height:4000)==(3000,2000))
        let initial=crop
        crop.rotateQuarter(1)
        close(crop.x,0.25);close(crop.y,0.2);close(crop.width,0.5);close(crop.height,0.5)
        precondition(crop.nativeDimensions(width:6000,height:4000)==(2000,3000))
        crop.rotateQuarter(-1)
        close(crop.x,initial.x);close(crop.y,initial.y)
        crop.angle=20
        precondition(crop.coverScale(width:6000,height:4000)>1)
        let (w,h)=crop.nativeDimensions(width:6000,height:4000)
        precondition(w<3000 && h<2000)
        let decoded=try JSONDecoder().decode(CropSettings.self,from:JSONEncoder().encode(crop))
        precondition(decoded==crop)
        precondition(CropSettings(dictionary:crop.dictionary)==crop.sanitized)
        let malformed=CropSettings(dictionary:["x":-4,"width":99,"height":0,"angle":999,"quarter_turns":-1])
        precondition(malformed.x==0 && malformed.width==1 && malformed.height==CropSettings.minimum && malformed.angle==45 && malformed.quarterTurns==3)

        let rect=CGRect(x:0.2,y:0.2,width:0.6,height:0.6)
        precondition(CropHandle.hit(CGPoint(x:0.2,y:0.2),rect:rect,tolerance:CGSize(width:0.03,height:0.03)) == .topLeft)
        let moved=CropHandle.move.dragged(rect:rect,start:CGPoint(x:0.5,y:0.5),end:CGPoint(x:2,y:-1))
        close(moved.minX,0.4);close(moved.minY,0);close(moved.width,0.6)
        let resized=CropHandle.topLeft.dragged(rect:rect,start:CGPoint(x:0.2,y:0.2),end:CGPoint(x:0.4,y:0.3))
        close(resized.minX,0.4);close(resized.minY,0.3);close(resized.maxX,0.8);close(resized.maxY,0.8)
        let locked=CropHandle.bottomRight.dragged(rect:rect,start:CGPoint(x:0.8,y:0.8),end:CGPoint(x:1,y:0.7),aspect:1)
        close(locked.width,locked.height);close(locked.minX,rect.minX);close(locked.minY,rect.minY)
        let new=CropHandle.new.dragged(rect:rect,start:CGPoint(x:0.1,y:0.1),end:CGPoint(x:0.5,y:0.7))
        close(new.width,0.4);close(new.height,0.6)
        print("Crop bounds, aspect locking, quarter turns, straighten coverage, dimensions and portable settings verified")
    }
}
