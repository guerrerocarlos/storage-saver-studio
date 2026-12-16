import Foundation

@main struct CameraImportTests {
    static func main() async throws {
        for name in ["A.RAF", "B.JPG", "C.heic", "DSC 0001.NEF"] {
            precondition(CameraImport.accepts(name))
        }
        for name in ["", ".", "x.MOV", "x.AVI", "x.sss.json", ".hidden.jpg", "../x.RAF",
                     "/x.RAF", "a/b.JPG", "a\\b.JPG", "a:b.JPG", "x\0.JPG"] {
            precondition(!CameraImport.accepts(name))
        }

        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: folder) }
        let name = "DSCF0001.RAF"
        func copy(_ data: Data) async throws -> URL {
            try await CameraImport.copy(name: name, bytes: Int64(data.count), to: folder) { staging in
                try data.write(to: staging.appendingPathComponent(name))
                return name
            }
        }
        let original = try await copy(Data([0, 1]))
        let repeatCopy = try await copy(Data([0, 1]))
        let collision = try await copy(Data([0, 2]))
        let repeatCollision = try await copy(Data([0, 2]))
        precondition(original.lastPathComponent == name && repeatCopy == original)
        precondition(collision.lastPathComponent == "DSCF0001-2.RAF" && repeatCollision == collision)
        let saved = try Data(contentsOf: original)
        precondition(saved == Data([0, 1]))

        for problem in ["short", "failure", "wrong name", "symlink"] {
            do {
                _ = try await CameraImport.copy(name: name, bytes: 2, to: folder) { staging in
                    let file = staging.appendingPathComponent(name)
                    if problem == "symlink" {
                        try fm.createSymbolicLink(at: file, withDestinationURL: original)
                    } else {
                        try Data([3]).write(to: file)
                    }
                    if problem == "failure" { throw CocoaError(.fileReadUnknown) }
                    return problem == "wrong name" ? "../" + name : name
                }
                preconditionFailure("Published a failed transfer: " + problem)
            } catch {}
        }
        let remaining = try fm.contentsOfDirectory(atPath: folder.path)
        precondition(Set(remaining) == [name, "DSCF0001-2.RAF"])
        print("Camera import tests passed")
    }
}
