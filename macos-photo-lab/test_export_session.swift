import Foundation

@main struct ExportSessionTests {
    static func main() {
        var session=ExportSession()
        let a=URL(fileURLWithPath:"/tmp/a.CR3"),b=URL(fileURLWithPath:"/tmp/b.CR3")
        let folder=URL(fileURLWithPath:"/tmp/export-a"),another=URL(fileURLWithPath:"/tmp/export-b")
        precondition(session.destination==nil)
        session.chooseDestination(folder)
        precondition(session.destination != nil)
        precondition(session.target(source:a,folder:folder,family:"JPEG")==nil)
        session.remember(source:a,folder:folder,family:"JPEG",file:folder.appendingPathComponent("a-20261208-123456.jpg"),sidecar:folder.appendingPathComponent(".sss/a-20261208-123456.jpg.sss.json"))
        let saved=session.target(source:a,folder:folder,family:"JPEG")
        precondition(saved?.sidecar=="a-20261208-123456.jpg.sss.json")
        precondition(saved?.file=="a-20261208-123456.jpg")
        precondition(session.target(source:b,folder:folder,family:"JPEG")==nil)
        precondition(session.target(source:a,folder:folder,family:"AVIF")==nil)
        session.remember(source:a,folder:folder,family:"AVIF",file:folder.appendingPathComponent("a-20261208-123456.avif"),sidecar:folder.appendingPathComponent(".sss/a-20261208-123456.avif.sss.json"))
        precondition(session.target(source:a,folder:folder,family:"AVIF")?.sidecar=="a-20261208-123456.avif.sss.json")
        precondition(session.target(source:a,folder:folder,family:"JPEG")==saved)
        let copy=VirtualPhotoCopy(),otherCopy=VirtualPhotoCopy()
        let copyName=copy.stem(for:a)+".jpg"
        precondition(session.target(source:a,folder:folder,family:"JPEG",copyID:copy.id)==nil)
        session.remember(source:a,folder:folder,family:"JPEG",copyID:copy.id,file:folder.appendingPathComponent(copyName),sidecar:folder.appendingPathComponent(".sss/"+copyName+".sss.json"))
        precondition(session.target(source:a,folder:folder,family:"JPEG",copyID:copy.id)?.file==copyName)
        precondition(session.target(source:a,folder:folder,family:"JPEG",copyID:otherCopy.id)==nil)
        precondition(session.target(source:a,folder:folder,family:"AVIF",copyID:copy.id)==nil)
        precondition(session.target(source:a,folder:folder,family:"JPEG")==saved)
        session.chooseDestination(another)
        precondition(session.target(source:a,folder:another,family:"JPEG")==nil)
        session.chooseDestination(folder)
        precondition(session.target(source:a,folder:folder,family:"JPEG")==saved)
        precondition(ExportSession().destination==nil)
        print("Session-only destination, exact overwrite pairs, per-source and codec isolation verified")
    }
}
