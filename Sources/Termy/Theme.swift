import AppKit

struct Theme {
    static let standard = "Termy"
    let name: String
    let colors: [Int]

    var background: NSColor { NSColor(colors[0]) }
    var foreground: NSColor { NSColor(colors[1]) }
    var cursor: NSColor { NSColor(colors[2]) }
    var cursorText: NSColor { NSColor(colors[3]) }
    var selection: NSColor { NSColor(colors[4]) }
    var selectionText: NSColor { NSColor(colors[5]) }
    var palette: ArraySlice<Int> { colors[6...] }
    var isLight: Bool {
        299 * (colors[0] >> 16) + 587 * (colors[0] >> 8 & 255) + 114 * (colors[0] & 255) > 127_500
    }

    init?(_ line: Substring) {
        let parts = line.split(separator: "\t")
        guard parts.count == 2 else { return nil }
        name = String(parts[0])
        colors = parts[1].split(separator: " ").compactMap { Int($0, radix: 16) }
        guard colors.count == 22 else { return nil }
    }

    static func load(_ file: URL? = Bundle.main.url(forResource: "Themes", withExtension: "txt")) -> [Theme] {
        guard let file, let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap(Theme.init)
    }

    private static var cached: (name: String, theme: Theme?)?
    static var current: Theme? {
        let name = Preferences.theme
        if name == standard { return nil }
        if cached?.name != name { cached = (name, load().first { $0.name == name }) }
        return cached?.theme
    }
}
