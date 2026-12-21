import AppKit
import SwiftUI
import CryptoKit

struct UpdateRelease: Decodable {
    static let repository = "guerrerocarlos/storage-saver-studio"
    struct Asset: Decodable {
        let name: String
        let size: Int64
    }
    let tagName: String
    let isDraft: Bool
    let isPrerelease: Bool
    let assets: [Asset]

    static func version(_ string: String) -> [Int]? {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        let numbers = parts.compactMap { Int($0) }
        return numbers.count == 3 ? numbers : nil
    }
    func installer(current: String, architecture: String) -> Asset? {
        guard !isDraft, !isPrerelease, tagName.hasPrefix("v"),
              let old = Self.version(current), let new = Self.version(String(tagName.dropFirst())),
              old.lexicographicallyPrecedes(new),
              assets.contains(where: { $0.name == "SHA256SUMS.txt" }) else { return nil }
        return assets.first { $0.name == "StorageSaverStudio-\(tagName.dropFirst())-macos-\(architecture).dmg" && $0.size > 0 }
    }
    static func checksum(_ contents: String, filename: String) -> String? {
        for line in contents.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.count == 2, String(fields[1]) == filename,
               fields[0].count == 64, fields[0].allSatisfy({ $0.isASCII && $0.isHexDigit }) {
                return fields[0].lowercased()
            }
        }
        return nil
    }
}

enum HomebrewUpdate {
    static let command = "brew update && brew upgrade guerrerocarlos/tap/storage-saver-studio"
    static let formula = "https://raw.githubusercontent.com/guerrerocarlos/homebrew-tap/main/Formula/storage-saver-studio.rb"

    static func availableVersion(current: String, formula: String) -> String? {
        guard let installed = UpdateRelease.version(current) else { return nil }
        for line in formula.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\"")
            guard line.hasSuffix("\""), fields.count == 2,
                  fields[0].trimmingCharacters(in: .whitespaces) == "version",
                  let latest = UpdateRelease.version(String(fields[1])) else { continue }
            return installed.lexicographicallyPrecedes(latest) ? String(fields[1]) : nil
        }
        return nil
    }
}

// A manual check always goes to GitHub, independent of the installer,
// the Homebrew publication schedule, and the background updater's phase.
enum ReleaseCheck: Hashable, Identifiable {
    case checking(String), available(String), current(String), failed(String)
    var id: Self { self }

    static let endpoint = URL(string: "https://api.github.com/repos/\(UpdateRelease.repository)/releases/latest")!

    static func changelog(_ version: String) -> URL {
        URL(string: "https://github.com/\(UpdateRelease.repository)/releases/tag/v\(version)")!
    }

    static func result(data: Data, status: Int, installed: String) -> Self {
        struct Release: Decodable {
            let tagName: String
            let draft: Bool
            let prerelease: Bool
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard status == 200, let release = try? decoder.decode(Release.self, from: data),
              !release.draft, !release.prerelease, release.tagName.hasPrefix("v"),
              let old = UpdateRelease.version(installed),
              let new = UpdateRelease.version(String(release.tagName.dropFirst())) else { return .failed(installed) }
        let version = String(release.tagName.dropFirst())
        return old.lexicographicallyPrecedes(new) ? .available(version) : .current(installed)
    }

    static func latest(installed: String) async -> Self {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("StorageSaverStudio/\(installed)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            return result(data: data, status: (response as? HTTPURLResponse)?.statusCode ?? 0, installed: installed)
        } catch {
            return .failed(installed)
        }
    }
}

struct ReleaseDialog: View {
    @Environment(\.dismiss) private var dismiss
    @State var status: ReleaseCheck
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch status {
            case .checking:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Checking GitHub for updates…").font(.headline)
                }
            case .available(let version):
                Text("Version \(version) available").font(.title2.bold())
                Link(destination: ReleaseCheck.changelog(version)) {
                    Label("View changelog on GitHub", systemImage: "arrow.up.right.square")
                }
                Divider()
                Text("Update with Homebrew").font(.headline)
                Text("Run this command in Terminal, then reopen Storage Saver Studio.")
                Text(verbatim: HomebrewUpdate.command)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            case .current(let version):
                Text("You’re up to date").font(.title2.bold())
                Text("Storage Saver Studio \(version) is installed.")
            case .failed:
                Text("Couldn’t check for updates").font(.title2.bold())
                Text("GitHub’s latest release is unavailable. Check your connection or try again later.")
            }
            HStack {
                if case .available = status {
                    Button(copied ? "Copied" : "Copy Command") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(HomebrewUpdate.command, forType: .string)
                    }
                } else if case .failed(let version) = status {
                    Button("Try Again") { status = .checking(version) }
                }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 480, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: status) {
            guard case .checking(let installed) = status else { return }
            let result = await ReleaseCheck.latest(installed: installed)
            if !Task.isCancelled { status = result }
        }
    }
}

private struct UpdateFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

final class AppUpdater: ObservableObject {
    enum Phase: Equatable {
        case idle, available(String), homebrewAvailable(String), downloading(Int), verifying, ready, installing, failed(String)
    }
    @Published private(set) var phase: Phase = .idle
    private let queue = DispatchQueue(label: "studio.updater", qos: .utility)
    @Published var releaseDialog: ReleaseCheck?
    private let repo = UpdateRelease.repository
    private var release: UpdateRelease?
    private var asset: UpdateRelease.Asset?
    private var staged: URL?
    private var timer: Timer?
    private var checking = false
    private let app = Bundle.main.bundleURL.resolvingSymlinksInPath()
    private let homebrew = ApplicationsShortcut.current != nil
    private let gh = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first { FileManager.default.isExecutableFile(atPath: $0) }

    private var eligible: Bool {
        app.pathExtension == "app" && !app.path.contains("/Cellar/") &&
        !app.path.contains("/AppTranslocation/") &&
        FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)
    }

    func start() {
        guard timer == nil, homebrew || (eligible && gh != nil) else { return }
        check()
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.check() }
    }

    private func check() {
        guard !checking, phase == .idle,
              let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String else { return }
        if homebrew {
            checking = true
            queue.async {
                let data = try? Self.run("/usr/bin/curl", ["--fail", "--silent", "--max-time", "15", HomebrewUpdate.formula])
                let version = data.flatMap { String(data: $0, encoding: .utf8) }
                    .flatMap { HomebrewUpdate.availableVersion(current: current, formula: $0) }
                DispatchQueue.main.async {
                    self.checking = false
                    if let version { self.phase = .homebrewAvailable(version) }
                }
            }
            return
        }
        guard let gh else { return }
        checking = true
        queue.async {
            let result = try? Self.run(gh, ["release", "view", "--repo", self.repo, "--json", "tagName,isDraft,isPrerelease,assets"])
            let release = result.flatMap { try? JSONDecoder().decode(UpdateRelease.self, from: $0) }
            #if arch(arm64)
            let architecture = "arm64"
            #else
            let architecture = "x86_64"
            #endif
            let asset = release?.installer(current: current, architecture: architecture)
            DispatchQueue.main.async {
                self.checking = false
                if let release, let asset {
                    self.release = release
                    self.asset = asset
                    self.phase = .available(release.tagName)
                }
            }
        }
    }

    func download() {
        guard let gh, let release, let asset else { return }
        switch phase { case .available, .failed: break; default: return }
        phase = .downloading(0)
        queue.async {
            let fm = FileManager.default
            let work = fm.temporaryDirectory.appendingPathComponent("studio-update-\(UUID().uuidString)", isDirectory: true)
            defer { try? fm.removeItem(at: work) }
            do {
                try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                let dmg = work.appendingPathComponent(asset.name)
                let process = Process()
                process.executableURL = URL(fileURLWithPath: gh)
                process.arguments = ["release", "download", release.tagName, "--repo", self.repo, "--pattern", asset.name, "--dir", work.path]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                while process.isRunning {
                    let size = (try? fm.attributesOfItem(atPath: dmg.path)[.size] as? NSNumber)?.int64Value ?? 0
                    let percent = min(99, Int(Double(size) / Double(asset.size) * 100))
                    DispatchQueue.main.async { self.phase = .downloading(percent) }
                    Thread.sleep(forTimeInterval: 0.2)
                }
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { throw UpdateFailure(message: "Download failed. Check GitHub access and try again.") }
                DispatchQueue.main.async { self.phase = .verifying }
                _ = try Self.run(gh, ["release", "download", release.tagName, "--repo", self.repo, "--pattern", "SHA256SUMS.txt", "--dir", work.path])
                let checksums = try String(contentsOf: work.appendingPathComponent("SHA256SUMS.txt"), encoding: .utf8)
                guard let expected = UpdateRelease.checksum(checksums, filename: asset.name),
                      try Self.hash(dmg) == expected else { throw UpdateFailure(message: "Installer checksum did not match.") }
                let mount = work.appendingPathComponent("mounted")
                try fm.createDirectory(at: mount, withIntermediateDirectories: false)
                _ = try Self.run("/usr/bin/hdiutil", ["attach", dmg.path, "-readonly", "-nobrowse", "-mountpoint", mount.path])
                defer { _ = try? Self.run("/usr/bin/hdiutil", ["detach", mount.path]) }
                let source = mount.appendingPathComponent("Storage Saver Studio.app")
                guard let bundle = Bundle(url: source),
                      bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
                      bundle.infoDictionary?["CFBundleShortVersionString"] as? String == String(release.tagName.dropFirst()) else {
                    throw UpdateFailure(message: "Unexpected application in installer.")
                }
                _ = try Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", source.path])
                let stage = self.app.deletingLastPathComponent().appendingPathComponent(".studio-update-\(UUID().uuidString).app")
                do {
                    _ = try Self.run("/usr/bin/ditto", [source.path, stage.path])
                    _ = try Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", stage.path])
                } catch {
                    try? fm.removeItem(at: stage)
                    throw error
                }
                DispatchQueue.main.async { self.staged = stage; self.phase = .ready }
            } catch {
                DispatchQueue.main.async { self.phase = .failed(error.localizedDescription) }
            }
        }
    }

    func install(flush: () -> Void) {
        guard phase == .ready, let staged else { return }
        // Install after the editor has exited. Keep the old bundle until the
        // replacement has been moved into place, restoring it on failure.
        let script = """
        while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done
        backup="$2.old-$$"
        if /bin/mv "$2" "$backup"; then
            if /bin/mv "$3" "$2"; then
                if /usr/bin/open "$2"; then
                    /bin/rm -rf "$backup"
                else
                    /bin/mv "$2" "$3"
                    /bin/mv "$backup" "$2"
                    /usr/bin/open "$2"
                fi
            else
                /bin/mv "$backup" "$2"
                /usr/bin/open "$2"
            fi
        else
            /usr/bin/open "$2"
        fi
        """
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/bash")
        helper.arguments = ["-c", script, "studio-update", String(ProcessInfo.processInfo.processIdentifier), app.path, staged.path]
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        flush()
        do {
            try helper.run()
            phase = .installing
            self.staged = nil
            NSApp.terminate(nil)
        } catch {
            phase = .ready
        }
    }

    func cleanUp() {
        if let staged { try? FileManager.default.removeItem(at: staged) }
    }

    private static func run(_ executable: String, _ arguments: [String]) throws -> Data {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateFailure(message: "Update operation failed: \(URL(fileURLWithPath: executable).lastPathComponent).") }
        return data
    }

    private static func hash(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty { hasher.update(data: data) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

private struct UpdatePillStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(UITheme.color("overlay.ink"))
            .padding(.horizontal, 14)
            .frame(height: 28)
            .background(
                UITheme.color("update.pill").opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.55),
                in: Capsule()
            )
            .contentShape(Capsule())
    }
}

struct UpdateToolbarButton: View {
    @ObservedObject var updater: AppUpdater
    let canRestart: Bool
    let flush: () -> Void

    var body: some View {
        Group {
            switch updater.phase {
            case .idle: EmptyView()
            case .available(let version):
                Button("⬇️ \(version)") { updater.download() }
                    .help("Download Storage Saver Studio \(version)")
            case .homebrewAvailable(let version):
                Button("Update to v\(version)") { updater.releaseDialog = .available(version) }
                    .help("View the GitHub changelog and Homebrew upgrade command")
            case .downloading(let percent):
                Button("Downloading \(percent)%") {}.disabled(true)
            case .verifying:
                Button("Verifying…") {}.disabled(true)
            case .ready:
                Button("Restart") { updater.install(flush: flush) }
                    .disabled(!canRestart)
                    .help(canRestart ? "Apply update and restart" : "Finish exporting or exit crop mode before restarting")
            case .installing:
                Button("Restarting…") {}.disabled(true)
            case .failed(let message):
                Button("Retry update") { updater.download() }.help(message)
            }
        }
        .buttonStyle(UpdatePillStyle())
        .fixedSize()
    }
}
