import AppKit
import Combine
import Observation
import SwiftUI

struct ThemeRGB: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double

    init(_ gray: Double) { self.init(gray, gray, gray) }

    init(_ red: Double, _ green: Double, _ blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    var native: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
    var swift: Color { Color(red: red, green: green, blue: blue) }
    func cg(alpha: Double = 1) -> CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
    var hex: String {
        String(format: "#%02X%02X%02X", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }

    init?(hex: String) {
        let digits = hex.dropFirst()
        guard hex.hasPrefix("#"), digits.count == 6,
              digits.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              let packed = UInt32(digits, radix: 16) else { return nil }
        self.init(Double(packed >> 16) / 255, Double((packed >> 8) & 255) / 255, Double(packed & 255) / 255)
    }
}

struct ThemePalette: Equatable, Sendable {
    private let overrides: [String: ThemeRGB]
    init(overrides: [String: ThemeRGB] = [:]) { self.overrides = overrides }

    var scopeColors: Self { Self(overrides: overrides.filter { $0.key.hasPrefix("scope.") }) }

    subscript(_ name: String) -> ThemeRGB { overrides[name] ?? Self.defaults[name]! }

    static let defaults: [String: ThemeRGB] = {
        var colors: [String: ThemeRGB] = [
            "window.chrome": .init(0.065), "window.card": .init(0.105),
            "window.divider": .init(0.25), "window.accent": .init(0.60),
            "viewer.background": .init(0), "graph.background": .init(0.035),
            "text.primary": .init(1), "text.secondary": .init(0.65),
            "overlay.ink": .init(1), "overlay.shade": .init(0),
            "save.pill": .init(0.48), "update.pill": .init(0, 0.48, 1),
            "status.idle": .init(0.20, 0.78, 0.35), "status.busy": .init(1, 0.23, 0.19),
            "filmstrip.pending": .init(0.50), "filmstrip.complete": .init(0.19, 0.82, 0.35),
            "filmstrip.rendering": .init(1, 0.27, 0.23),
            "filmstrip.cell": .init(0.115), "filmstrip.selected": .init(0.19), "filmstrip.active": .init(0.26),
            "filmstrip.selectionBorder": .init(0.52), "filmstrip.activeBorder": .init(0.85),
            "filmstrip.reviewMark": .init(1), "filmstrip.exportMark": .init(1),
            "slider.thumb": .init(0.72), "slider.thumbTracking": .init(0.86),
            "slider.track.1": .init(0.30), "slider.track.2": .init(0.56),
            "slider.warmth.1": .init(0.20,0.40,0.78), "slider.warmth.2": .init(0.84,0.68,0.22),
            "slider.tint.1": .init(0.26,0.66,0.32), "slider.tint.2": .init(0.73,0.30,0.68),
            "switch.on": .init(0.48), "switch.off": .init(0.18),
            "switch.thumbOn": .init(0.95), "switch.thumbOff": .init(0.72),
            "crop.shade": .init(0), "crop.grid": .init(1),
            "crop.border": .init(1), "crop.handle": .init(1), "crop.handleBorder": .init(0),
            "curve.grid": .init(0.50), "curve.luminance": .init(0.72),
            "curve.red": .init(0.90), "curve.green": .init(0.66), "curve.blue": .init(0.42),
            "scope.grid": .init(1), "scope.label": .init(0.66), "scope.histogramLuma": .init(1),
            "scope.histogramRed": .init(1,0.34,0.34), "scope.histogramGreen": .init(0.34,0.94,0.45),
            "scope.waveform": .init(0.88,0.92,0.90), "scope.red": .init(1,0.32,0.32),
            "scope.green": .init(0.30,0.95,0.45), "scope.blue": .init(0.36,0.58,1),
            "scope.vectorInk": .init(0.70),
        ]
        func swatch(_ angle: Double, _ lightness: Double, _ chroma: Double) -> ThemeRGB {
            let radians = angle * Double.pi / 180
            var c = chroma
            var rgb = (0.0, 0.0, 0.0)
            for _ in 0..<20 {
                let a = cos(radians)*c, b = sin(radians)*c
                let l = pow(lightness+0.3963377774*a+0.2158037573*b,3)
                let m = pow(lightness-0.1055613458*a-0.0638541728*b,3)
                let s = pow(lightness-0.0894841775*a-1.2914855480*b,3)
                rgb = (4.0767416621*l-3.3077115913*m+0.2309699292*s,
                       -1.2684380046*l+2.6097574011*m-0.3413193965*s,
                       -0.0041960863*l-0.7034186147*m+1.7076147010*s)
                if [rgb.0,rgb.1,rgb.2].allSatisfy({ (0...1).contains($0) }) { break }
                c *= 0.82
            }
            func gamma(_ v: Double) -> Double {
                let value = min(1, max(0, v))
                return value <= 0.0031308 ? 12.92*value : 1.055*pow(value,1/2.4)-0.055
            }
            return ThemeRGB(gamma(rgb.0), gamma(rgb.1), gamma(rgb.2))
        }
        func gradient(_ key: String, _ values: [ThemeRGB]) {
            for (index, value) in values.enumerated() { colors["\(key).\(index+1)"] = value }
        }
        gradient("slider.saturation", [0,0.08,0.20].map { swatch(25,0.65,$0) })
        gradient("slider.vibrance", [0,0.06,0.16].map { swatch(175,0.68,$0) })
        for sector in 1...12 {
            let angle = Double(sector-1)*30
            colors["hue.\(sector).dot"] = swatch(angle,0.65,0.20)
            gradient("hue.\(sector).saturation", [0,0.07,0.13,0.20].map { swatch(angle,0.65,$0) })
            gradient("hue.\(sector).luminance", [0.30,0.65,0.90].map { swatch(angle,$0,0.12) })
            gradient("hue.\(sector).rotation", [-60,-30,0,30,60].map { swatch(angle+$0,0.65,0.12) })
        }
        let targets: [(String, ThemeRGB)] = [("R",.init(1,0,0)),("Y",.init(1,1,0)),("G",.init(0,1,0)),
                                             ("C",.init(0,1,1)),("B",.init(0,0,1)),("M",.init(1,0,1))]
        for (name, color) in targets {
            colors["scope.target.\(name)"] = ThemeRGB(color.red*0.8+0.2,color.green*0.8+0.2,color.blue*0.8+0.2)
        }
        return colors
    }()

    static var defaultText: String {
        """
        # Storage Saver Studio UI colors
        # Edit a value to #RRGGBB and save to apply it immediately.
        # Remove a setting or leave it commented to use its default.
        # Native macOS controls and system cursors use the system appearance.

        """ + defaults.keys.sorted { $0.compare($1, options: .numeric) == .orderedAscending }
            .map { "\($0) = \(defaults[$0]!.hex)\n" }.joined()
    }

    struct InvalidLine: LocalizedError {
        let number: Int
        var errorDescription: String? { "Invalid theme setting on line \(number). Use a unique color name and #RRGGBB." }
    }

    static func parse(_ text: String) throws -> Self {
        var values: [String: ThemeRGB] = [:]
        let lines = text.components(separatedBy: .newlines)
        for (index, rawLine) in lines.enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let pair = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2, let base = defaults[pair[0]], values[pair[0]] == nil,
                  let rgb = ThemeRGB(hex: pair[1]) else { throw InvalidLine(number: index+1) }
            values[pair[0]] = rgb.hex == base.hex ? base : rgb
        }
        return Self(overrides: values.filter { $0.value != defaults[$0.key] })
    }
}

@Observable final class UITheme {
    typealias Subscription = AnyCancellable
    static let shared = UITheme()
    static let didChange = Notification.Name("StorageSaverStudio.UIThemeChanged")
    private(set) var palette = ThemePalette()
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var fileWatcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var pending: DispatchWorkItem?
    @ObservationIgnored private var lastError: String?
    @ObservationIgnored private var onError: ((String) -> Void)?
    let file: URL

    init(file: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Storage Saver Studio", isDirectory: true).appendingPathComponent("UI Colors.txt")) {
        self.file = file
    }

    static func color(_ key: String) -> Color { shared.palette[key].swift }
    static func native(_ key: String) -> NSColor { shared.palette[key].native }

    static func observe(_ update: @escaping () -> Void) -> Subscription {
        NotificationCenter.default.publisher(for: didChange, object: shared).sink { _ in update() }
    }

    func start(onError: @escaping (String) -> Void) {
        self.onError = onError
        do {
            try prepareFile()
            try watchDirectory()
            reload()
        } catch { report(error) }
    }

    func openInEditor() {
        do {
            try prepareFile()
            try watchDirectory()
            reload()
            if !NSWorkspace.shared.open(file) { onError?("Could not open UI Colors.txt in a text editor.") }
        } catch { report(error) }
    }

    private func prepareFile() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        try Data(ThemePalette.defaultText.utf8).write(to: file, options: .withoutOverwriting)
    }

    private func watchDirectory() throws {
        guard watcher == nil else { return }
        let descriptor = open(file.deletingLastPathComponent().path, O_EVTONLY)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
            eventMask: [.write, .rename, .delete, .revoke], queue: .main)
        source.setEventHandler { [weak self] in self?.scheduleReload() }
        source.setCancelHandler { close(descriptor) }
        watcher = source
        source.resume()
    }

    private func watchFile() {
        guard fileWatcher == nil else { return }
        let descriptor = open(file.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
            eventMask: [.write, .extend, .rename, .delete, .revoke], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self, let watcher = self.fileWatcher else { return }
            if !watcher.data.intersection([.rename, .delete, .revoke]).isEmpty {
                watcher.cancel()
                self.fileWatcher = nil
            }
            self.scheduleReload()
        }
        source.setCancelHandler { close(descriptor) }
        fileWatcher = source
        source.resume()
    }

    private func scheduleReload() {
        pending?.cancel()
        let job = DispatchWorkItem { [weak self] in self?.reload() }
        pending = job
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: job)
    }

    func reload() {
        watchFile()
        do {
            let next = try ThemePalette.parse(String(contentsOf: file, encoding: .utf8))
            lastError = nil
            if next != palette {
                palette = next
                NotificationCenter.default.post(name: Self.didChange, object: self)
            }
        } catch { report(error) }
    }

    private func report(_ error: Error) {
        let message = error.localizedDescription
        guard message != lastError else { return }
        lastError = message
        onError?("Could not read UI colors. \(message)")
    }

    deinit { watcher?.cancel(); fileWatcher?.cancel(); pending?.cancel() }
}
