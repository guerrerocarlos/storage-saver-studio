import AppKit
import Darwin
import Foundation

struct ApplicationsShortcut: Sendable {
    static let formula = "storage-saver-studio"
    static let app = "Storage Saver Studio.app"
    static let current = ApplicationsShortcut(bundle: Bundle.main.bundleURL)
    let prefix: URL
    let bundle: URL

    private struct Receipt: Decodable {
        struct Source: Decodable { let tap: String; let spec: String }
        let source: Source
    }

    init?(bundle: URL, prefixes: [String] = ["/opt/homebrew", "/usr/local"]) {
        let actual = bundle.resolvingSymlinksInPath()
        let keg = actual.deletingLastPathComponent()
        let root = keg.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard prefixes.contains(root.path),
              actual.lastPathComponent == Self.app,
              keg.deletingLastPathComponent().path == root.appendingPathComponent("Cellar/\(Self.formula)").path,
              let data = try? Data(contentsOf: keg.appendingPathComponent("INSTALL_RECEIPT.json")),
              let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
              receipt.source.spec == "stable",
              ["guerrerocarlos/tap", "guerrerocarlos/storage-saver-studio"].contains(receipt.source.tap) else { return nil }
        prefix = root
        self.bundle = actual
    }

    // Never replace an existing app or dangling link. Point at opt so the
    // shortcut follows formula upgrades without rewriting Applications.
    func install(automatic: Bool,
                 system: URL = URL(fileURLWithPath: "/Applications"),
                 personal: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
                 defaults: UserDefaults = .standard) throws -> URL? {
        let fm = FileManager.default
        let key = "HomebrewApplicationsShortcutCreated"
        if automatic && (defaults.bool(forKey: key) ||
            fm.fileExists(atPath: prefix.appendingPathComponent("Caskroom/\(Self.formula)-app").path)) {
            return nil
        }
        let target = prefix.appendingPathComponent("opt/\(Self.formula)/\(Self.app)")
        guard target.resolvingSymlinksInPath().path == bundle.path,
              fm.fileExists(atPath: bundle.path) else { throw CocoaError(.fileNoSuchFile) }

        let names = [Self.app, "Storage Saver Studio (Homebrew).app"]
        for folder in [system, personal] {
            for name in names {
                let link = folder.appendingPathComponent(name)
                if (try? fm.destinationOfSymbolicLink(atPath: link.path)) == target.path {
                    defaults.set(true, forKey: key)
                    return link
                }
            }
        }
        func create(in folder: URL) throws -> URL {
            for name in names {
                let link = folder.appendingPathComponent(name)
                if symlink(target.path, link.path) == 0 {
                    defaults.set(true, forKey: key)
                    return link
                }
                if errno != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
            throw CocoaError(.fileWriteFileExists)
        }
        do {
            return try create(in: system)
        } catch let error as POSIXError where [.EACCES, .EPERM, .EROFS].contains(error.code) {
            try fm.createDirectory(at: personal, withIntermediateDirectories: true)
            return try create(in: personal)
        }
    }

    @MainActor
    static func add(automatic: Bool) async {
        guard let current else { return }
        do {
            let link = try await Task.detached(priority: .utility) {
                try current.install(automatic: automatic)
            }.value
            if !automatic, let link {
                NSWorkspace.shared.activateFileViewerSelecting([link])
            }
        } catch {
            if automatic {
                NSLog("Could not add Storage Saver Studio to Applications: %@", error.localizedDescription)
            } else {
                let alert = NSAlert()
                alert.messageText = "Couldn’t add Storage Saver Studio to Applications"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }
}
