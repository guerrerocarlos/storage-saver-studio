import Foundation

@main struct ShortcutTests {
    static func main() throws {
        let id = UUID().uuidString
        let fm = FileManager.default
        let defaults = UserDefaults(suiteName: id)!
        let root = fm.temporaryDirectory.appendingPathComponent(id).resolvingSymlinksInPath()
        let keg = root.appendingPathComponent("Cellar/storage-saver-studio/1.0.0")
        let app = keg.appendingPathComponent("Storage Saver Studio.app")
        let opt = root.appendingPathComponent("opt/storage-saver-studio")
        let shared = root.appendingPathComponent("Applications")
        let local = root.appendingPathComponent("Home/Applications")
        let link = shared.appendingPathComponent("Storage Saver Studio.app")
        let cask = root.appendingPathComponent("Caskroom/storage-saver-studio-app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: id)
            try? fm.removeItem(at: root)
        }
        try fm.createDirectory(at: shared, withIntermediateDirectories: true)
        try fm.createDirectory(at: opt.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: opt, withDestinationURL: keg)
        func receipt(_ tap: String, spec: String = "stable") throws {
            let json = try JSONSerialization.data(withJSONObject: ["source":["tap":tap,"spec":spec]])
            try json.write(to: keg.appendingPathComponent("INSTALL_RECEIPT.json"))
        }
        func managed() -> ApplicationsShortcut? {
            ApplicationsShortcut(bundle: app, prefixes: [root.path])
        }
        precondition(managed() == nil)
        try receipt("other/tap")
        precondition(managed() == nil)
        try receipt("guerrerocarlos/tap", spec: "head")
        precondition(managed() == nil)
        try receipt("guerrerocarlos/tap")
        precondition(ApplicationsShortcut(bundle: app) == nil)
        let shortcut = managed()!
        func install(_ automatic: Bool = true) throws -> URL? {
            try shortcut.install(automatic: automatic, system: shared, personal: local, defaults: defaults)
        }
        try fm.createDirectory(at: cask, withIntermediateDirectories: true)
        let skipped = try install()
        precondition(skipped == nil)
        try fm.removeItem(at: cask)
        try fm.createDirectory(at: link, withIntermediateDirectories: true)
        let alternate = try install(false)!
        precondition(alternate.lastPathComponent == "Storage Saver Studio (Homebrew).app")
        try fm.removeItem(at: alternate)
        defaults.removePersistentDomain(forName: id)
        precondition(fm.fileExists(atPath: link.path))
        try fm.removeItem(at: link)
        let created = try install()
        precondition(created?.path == link.path)
        precondition(link.resolvingSymlinksInPath().path == app.path)
        try fm.removeItem(at: link)
        let removed = try install()
        precondition(removed == nil && !fm.fileExists(atPath: link.path))
        let repaired = try install(false)
        precondition(repaired?.path == link.path)
        if getuid() != 0 {
            try fm.removeItem(at: link)
            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: shared.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shared.path) }
            let fallback = try install(false)
            precondition(fallback?.deletingLastPathComponent().path == local.path)
            try fm.removeItem(at: fallback!)
        }
        _ = try install(false)
        let next = root.appendingPathComponent("Cellar/storage-saver-studio/1.0.1/Storage Saver Studio.app")
        try fm.createDirectory(at: next, withIntermediateDirectories: true)
        try fm.removeItem(at: opt)
        try fm.createSymbolicLink(at: opt, withDestinationURL: next.deletingLastPathComponent())
        precondition(link.resolvingSymlinksInPath().path == next.path)
        print("Applications shortcut tests passed")
    }
}
