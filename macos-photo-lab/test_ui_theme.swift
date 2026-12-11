import Foundation

@main struct UIThemeTests {
    static func main() throws {
        let defaults = try ThemePalette.parse(ThemePalette.defaultText)
        precondition(defaults == ThemePalette())
        precondition(ThemePalette.defaultText.split(separator: "\n").filter { $0.contains(" = ") }.count == ThemePalette.defaults.count)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("UI Colors.txt")
        let theme = UITheme(file: file)
        var errors: [String] = []
        theme.start { errors.append($0) }
        precondition(FileManager.default.fileExists(atPath: file.path))

        func waitFor(_ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(3)
            while !condition() && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            precondition(condition(), "Theme did not reload after a file save")
        }

        try Data("window.chrome = #123456\n".utf8).write(to: file)
        waitFor { theme.palette["window.chrome"].hex == "#123456" }
        try Data("window.chrome = #ABCDEF\n".utf8).write(to: file, options: .atomic)
        waitFor { theme.palette["window.chrome"].hex == "#ABCDEF" }
        try Data("window.chrome = #XYZXYZ\n".utf8).write(to: file)
        waitFor { errors.count == 1 }
        precondition(theme.palette["window.chrome"].hex == "#ABCDEF")
        try Data("# Reset\n".utf8).write(to: file, options: .atomic)
        waitFor { theme.palette == defaults }
        print("Theme defaults, in-place and atomic saves, invalid edits and reset verified")
    }
}
