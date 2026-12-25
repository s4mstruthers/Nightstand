import Foundation
import Observation

/// How pages look in the reader. One choice for every book.
struct ReaderSettings: Codable, Hashable, Sendable {
    enum Theme: String, Codable, CaseIterable, Identifiable, Sendable {
        case automatic, white, sepia, grey, night
        var id: String { rawValue }
        var label: String {
            switch self {
            case .automatic: "Match System"
            case .white: "White"
            case .sepia: "Sepia"
            case .grey: "Grey"
            case .night: "Night"
            }
        }

        func colors(systemDark: Bool) -> Colors {
            switch self {
            case .automatic: (systemDark ? Theme.grey : .white).colors(systemDark: systemDark)
            case .white: Colors(background: 0xFFFFFF, foreground: 0x1D1D1F, link: 0x0A60C2, isDark: false, recolor: false)
            case .sepia: Colors(background: 0xF6EDDC, foreground: 0x4B3A28, link: 0x9A4B12, isDark: false, recolor: true)
            case .grey: Colors(background: 0x2B2B2E, foreground: 0xD8D8DC, link: 0x7FB8FF, isDark: true, recolor: true)
            case .night: Colors(background: 0x000000, foreground: 0xB4B4B8, link: 0x6FA8F0, isDark: true, recolor: true)
            }
        }
    }

    struct Colors: Hashable, Sendable {
        var background: Int
        var foreground: Int
        var link: Int
        var isDark: Bool
        /// Whether the book's own colours give way to these. On white they are left as the publisher set them.
        var recolor: Bool

        static func css(_ value: Int) -> String { String(format: "#%06X", value) }
    }

    enum Spacing: String, Codable, CaseIterable, Identifiable, Sendable {
        case publisher, tight, normal, loose
        var id: String { rawValue }
        var label: String {
            switch self {
            case .publisher: "Book's Own"
            case .tight: "Tight"
            case .normal: "Normal"
            case .loose: "Loose"
            }
        }
        var value: Double? {
            switch self {
            case .publisher: nil
            case .tight: 1.3
            case .normal: 1.55
            case .loose: 1.85
            }
        }
    }

    enum Margins: String, Codable, CaseIterable, Identifiable, Sendable {
        case narrow, normal, wide
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
        /// The longest line, in the web view's units: about 16 to a letter's height at any text size.
        var lineLength: Double {
            switch self {
            case .narrow: 820
            case .normal: 620
            case .wide: 480
            }
        }
        var minimum: Double {
            switch self {
            case .narrow: 24
            case .normal: 44
            case .wide: 72
            }
        }
    }

    enum Alignment: String, Codable, CaseIterable, Identifiable, Sendable {
        case publisher, justified, left
        var id: String { rawValue }
        var label: String {
            switch self {
            case .publisher: "Book's Own"
            case .justified: "Justified"
            case .left: "Left"
            }
        }
    }

    enum Columns: Int, Codable, CaseIterable, Identifiable, Sendable {
        case automatic, one, two
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .automatic: "Automatic"
            case .one: "One Page"
            case .two: "Two Pages"
            }
        }
    }

    var theme: Theme = .automatic
    /// Text size as a percentage of the usual 17 points.
    var textSize = 100
    /// A name from `ReaderFont`, or nil for the book's own font.
    var font: String?
    var spacing: Spacing = .publisher
    var margins: Margins = .normal
    var alignment: Alignment = .publisher
    var hyphenate = false
    /// Pages to turn, as opposed to scrolling through a chapter.
    var paged = true
    var columns: Columns = .automatic
    var animate = true

    static let sizes = [70, 80, 90, 100, 110, 120, 135, 150, 170, 190, 220, 260]

    init() {}

    /// Settings saved by another version may lack a key; it takes its default instead of losing the rest.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        theme = value(.theme, .automatic)
        textSize = min(max(value(.textSize, 100), 50), 300)
        font = (try? container.decodeIfPresent(String.self, forKey: .font)) ?? nil
        spacing = value(.spacing, .publisher)
        margins = value(.margins, .normal)
        alignment = value(.alignment, .publisher)
        hyphenate = value(.hyphenate, false)
        paged = value(.paged, true)
        columns = value(.columns, .automatic)
        animate = value(.animate, true)
    }

    /// How much the web view enlarges the page. 17 points is a comfortable size on a screen; books expect 16.
    var zoom: Double { Double(textSize) / 100 * 17 / 16 }

    /// What the page script needs, in the names it uses.
    func script(systemDark: Bool, publication: ReaderPublication, fonts: [ReaderFont]) -> [String: Any] {
        let colors = theme.colors(systemDark: systemDark)
        let chosen = font.flatMap { name in fonts.first { $0.name == name } }
        let highlightAlpha = colors.isDark ? 0.38 : 0.5
        var settings: [String: Any] = [
            "paged": paged || publication.fixedLayout,
            "columns": columns.rawValue,
            "zoom": zoom,
            "minimumMargin": margins.minimum,
            "lineLength": margins.lineLength,
            "background": Colors.css(colors.background),
            "foreground": Colors.css(colors.foreground),
            "link": Colors.css(colors.link),
            "recolor": colors.recolor,
            "hit": colors.isDark ? "rgba(255, 159, 10, 0.55)" : "rgba(255, 159, 10, 0.6)",
            "highlightColors": Dictionary(uniqueKeysWithValues: HighlightColor.allCases.map { color in
                (color.rawValue, "rgba(\(color.rgb.0), \(color.rgb.1), \(color.rgb.2), \(highlightAlpha))")
            }),
            "animate": animate,
            "rightToLeft": publication.rightToLeft,
            "fixedLayout": publication.fixedLayout,
        ]
        if hyphenate { settings["hyphenate"] = true }
        if let height = spacing.value { settings["lineHeight"] = height }
        switch alignment {
        case .publisher: break
        case .justified: settings["align"] = "justify"
        case .left: settings["align"] = "start"
        }
        if let chosen {
            settings["fontFamily"] = chosen.css
            settings["fontFaces"] = chosen.faces
        }
        return settings
    }
}

/// A font to read in: one that comes with the system, or one from My Fonts.
struct ReaderFont: Identifiable, Hashable, Sendable {
    var name: String
    /// The value for CSS `font-family`.
    var css: String
    /// `@font-face` rules that load it, for a font from the library's Fonts folder.
    var faces = ""
    var id: String { name }

    static let builtIn = [
        ReaderFont(name: "New York", css: "ui-serif, serif"),
        ReaderFont(name: "Georgia", css: "Georgia, serif"),
        ReaderFont(name: "Charter", css: "Charter, serif"),
        ReaderFont(name: "Palatino", css: "Palatino, serif"),
        ReaderFont(name: "Iowan Old Style", css: "'Iowan Old Style', serif"),
        ReaderFont(name: "San Francisco", css: "-apple-system, sans-serif"),
        ReaderFont(name: "Avenir Next", css: "'Avenir Next', sans-serif"),
        ReaderFont(name: "Helvetica Neue", css: "'Helvetica Neue', sans-serif"),
    ]

    /// Where the web view asks for the files of My Fonts.
    static let path = "\(ReaderPublication.own)fonts/"

    static func mine(in root: URL) -> [ReaderFont] {
        FontLibrary.fonts(in: FontLibrary.folder(in: root)).map { font in
            let family = "ns-" + font.name.filter { $0.isLetter || $0.isNumber }
            let faces = font.files.map { file -> String in
                let style = file.deletingPathExtension().lastPathComponent.split(separator: "-").last?.lowercased() ?? ""
                let name = file.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
                return "@font-face { font-family: '\(family)'; src: url('/\(path)\(name)'); "
                    + "font-weight: \(style.contains("bold") ? "bold" : "normal"); "
                    + "font-style: \(style.contains("italic") ? "italic" : "normal"); }"
            }.joined(separator: "\n")
            return ReaderFont(name: font.displayName, css: "'\(family)', serif", faces: faces)
        }
    }
}

/// The reader's settings, shared by every open book and kept between launches.
@MainActor @Observable
final class ReaderPreferences {
    static let shared = ReaderPreferences()

    var settings: ReaderSettings {
        didSet {
            guard settings != oldValue, let data = try? JSONEncoder().encode(settings) else { return }
            UserDefaults.standard.set(data, forKey: "readerSettings")
        }
    }

    private init() {
        settings = UserDefaults.standard.data(forKey: "readerSettings")
            .flatMap { try? JSONDecoder().decode(ReaderSettings.self, from: $0) } ?? ReaderSettings()
    }

    func changeSize(by steps: Int) {
        let sizes = ReaderSettings.sizes
        let nearest = sizes.indices.min { abs(sizes[$0] - settings.textSize) < abs(sizes[$1] - settings.textSize) } ?? 3
        settings.textSize = sizes[min(max(nearest + steps, 0), sizes.count - 1)]
    }
}
