import Foundation

/// What reading a book in Nightstand leaves behind, kept with the book in `library.json`.
///
/// A place is a chapter (or a page, in a PDF) and a number of characters into its text, so it holds whatever the
/// font, the window or the device.
struct ReaderRecord: Codable, Hashable, Sendable {
    struct Place: Codable, Hashable, Sendable {
        var chapter: Int
        var offset: Int
        /// How far through the book, 0 to 1.
        var progress: Double
        var date: Date
    }

    struct Bookmark: Identifiable, Codable, Hashable, Sendable {
        var id = UUID()
        var chapter: Int
        var offset: Int
        var progress: Double
        /// The chapter's name and the first words of the page, to recognise it by.
        var title: String
        var excerpt: String
        var date: Date
    }

    var place: Place?
    var bookmarks: [Bookmark] = []
    /// Time spent reading here, kept apart from the e-reader's own count so that syncing can't replace it.
    var seconds = 0
}

/// The colours a passage can be highlighted in.
enum HighlightColor: String, CaseIterable, Identifiable, Sendable {
    case yellow, green, blue, pink, purple

    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    /// Red, green and blue, 0 to 255.
    var rgb: (Int, Int, Int) {
        switch self {
        case .yellow: (255, 214, 64)
        case .green: (112, 214, 128)
        case .blue: (104, 178, 255)
        case .pink: (255, 134, 172)
        case .purple: (186, 148, 255)
        }
    }
}

extension Highlight {
    /// Made in Nightstand's own reader, as opposed to synced from an e-reader.
    var isFromReader: Bool { chapter != nil }
    var highlightColor: HighlightColor { color.flatMap(HighlightColor.init) ?? .yellow }

    static func made(text: String, chapter: Int, start: Int, end: Int, color: HighlightColor) -> Highlight {
        Highlight(id: "nightstand-\(UUID().uuidString)", text: text, note: nil, date: Date(), color: color.rawValue,
                  chapter: chapter, start: start, end: end)
    }
}

extension Book {
    /// Time spent reading, on the e-reader and in Nightstand together.
    var totalReadingSeconds: Int? {
        let total = (readingSeconds ?? 0) + (reader?.seconds ?? 0)
        return total > 0 ? total : nil
    }
}
