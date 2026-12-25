import Foundation

/// A book opened for reading: its chapters in order, its table of contents, and everything its pages load.
/// EPUB, KEPUB, FB2, comics (CBZ) and plain text all become one of these, so the rest of the reader has one
/// kind of book to deal with. PDFs are read with PDFKit instead; see `PDFReaderModel`.
struct ReaderPublication: Sendable {
    enum Failure: LocalizedError {
        case protected, empty, unsupported(String)
        var errorDescription: String? {
            switch self {
            case .protected: "This book is protected by its shop (DRM), so only the shop's own app can open it."
            case .empty: "There's nothing to read in this book's file."
            case .unsupported(let format): "Nightstand can't show \(format) books itself."
            }
        }
    }

    struct Chapter: Sendable {
        /// Where the chapter is inside the book, which is also its address in the web view.
        var path: String
        var text: String
        var heading: String?
        /// How much of the book it is, for turning a place into a percentage.
        var weight: Int { max(1, text.utf16.count) }
    }

    struct Entry: Sendable {
        var title: String
        var chapter: Int
        var fragment: String?
        var depth: Int
    }

    struct Resource: Sendable {
        var data: Data
        var mime: String
    }

    struct Hit: Identifiable, Sendable, Hashable {
        var chapter: Int
        var start: Int
        var end: Int
        var text: String
        var before: String
        var after: String
        var id: String { "\(chapter)-\(start)" }
    }

    static let scheme = "nightstand-book"
    /// Pages and pictures the reader makes itself live under here, out of the way of the book's own files.
    static let own = ".nightstand/"

    private(set) var chapters: [Chapter] = []
    private(set) var contents: [Entry] = []
    private(set) var rightToLeft = false
    /// The publisher placed everything on pages of a fixed size, as in picture books.
    private(set) var fixedLayout = false
    /// A comic: every page is one picture.
    private(set) var isComic = false

    private var archive: ReaderArchive?
    private var types: [String: String] = [:]
    private var made: [String: Resource] = [:]
    private var chapterIndex: [String: Int] = [:]
    /// The weight of everything before each chapter, and of the whole book at the end.
    private var starts: [Int] = [0]

    // MARK: Opening

    static func open(_ url: URL, format: BookFormat) throws -> ReaderPublication {
        var book = ReaderPublication()
        switch format {
        case .epub, .kepub: try book.readEPUB(ReaderArchive(url))
        case .cbz: try book.readComic(ReaderArchive(url))
        case .txt: book.readText(ReaderText.decode(try Data(contentsOf: url)))
        case .fb2: try book.readFB2(Data(contentsOf: url))
        default: throw Failure.unsupported(format.label)
        }
        guard !book.chapters.isEmpty else { throw Failure.empty }
        book.finish()
        return book
    }

    private mutating func finish() {
        for (index, chapter) in chapters.enumerated() {
            if chapterIndex[chapter.path] == nil { chapterIndex[chapter.path] = index }
            starts.append(starts[index] + chapter.weight)
        }
        if contents.isEmpty, !isComic {
            contents = chapters.enumerated().compactMap { index, chapter in
                chapter.heading.map { Entry(title: $0, chapter: index, depth: 0) }
            }
        }
    }

    // MARK: Addresses

    func url(forPath path: String, fragment: String? = nil) -> URL? {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = "book"
        components.path = "/" + path
        components.fragment = fragment
        return components.url
    }

    func url(forChapter index: Int) -> URL? { url(forPath: chapters[index].path) }

    static func path(of url: URL) -> String { String(url.path(percentEncoded: false).drop { $0 == "/" }) }

    func chapter(at path: String) -> Int? {
        chapterIndex[path] ?? archive?.name(for: path).flatMap { chapterIndex[$0] }
    }

    /// What the web view gets when a page asks for a file.
    func resource(at path: String) -> Resource? {
        if let resource = made[path] { return resource }
        guard let data = try? archive?.contents(of: path) else { return nil }
        if chapterIndex[path] != nil {
            let page = ReaderText.page(data)
            return Resource(data: page.data, mime: page.mime)
        }
        return Resource(data: data, mime: types[path] ?? Self.mime(forPath: path))
    }

    static func mime(forPath path: String) -> String {
        switch path.split(separator: ".").last?.lowercased() ?? "" {
        case "css": "text/css"
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "avif": "image/avif"
        case "bmp": "image/bmp"
        case "svg": "image/svg+xml"
        case "xhtml", "html", "htm": "application/xhtml+xml"
        case "ttf": "font/ttf"
        case "otf": "font/otf"
        case "woff": "font/woff"
        case "woff2": "font/woff2"
        case "mp3": "audio/mpeg"
        case "m4a", "mp4": "video/mp4"
        default: "application/octet-stream"
        }
    }

    /// Resolves a link inside the book against the file it is in.
    static func resolve(_ href: String, from path: String) -> (path: String, fragment: String?) {
        let pieces = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let fragment = pieces.count > 1 && !pieces[1].isEmpty ? pieces[1].removingPercentEncoding ?? pieces[1] : nil
        let target = pieces[0].removingPercentEncoding ?? pieces[0]
        guard !target.isEmpty else { return (path, fragment) }
        var parts = target.hasPrefix("/") ? [] : path.split(separator: "/").dropLast().map(String.init)
        for part in target.split(separator: "/") {
            if part == ".." { _ = parts.popLast() } else if part != "." { parts.append(String(part)) }
        }
        return (parts.joined(separator: "/"), fragment)
    }

    // MARK: Places

    /// How far through the book a place is, 0 to 1.
    func progress(chapter: Int, offset: Int) -> Double {
        guard chapters.indices.contains(chapter), let whole = starts.last else { return 0 }
        return Double(starts[chapter] + min(max(offset, 0), chapters[chapter].weight)) / Double(whole)
    }

    func place(at progress: Double) -> (chapter: Int, offset: Int) {
        let wanted = Int(min(max(progress, 0), 1) * Double(starts.last ?? 0))
        let chapter = min(chapters.count, max(1, starts.firstIndex { $0 > wanted } ?? chapters.count)) - 1
        return (chapter, min(wanted - starts[chapter], chapters[chapter].weight - 1))
    }

    /// The chapter's name in the table of contents, or the last one named before it.
    func title(ofChapter index: Int) -> String? {
        contents.last { $0.chapter <= index }?.title
    }

    // MARK: Searching

    /// Every place some words appear, in order. Spaces match line breaks, and straight quotes match curly ones.
    func search(_ query: String, limit: Int = 500) -> [Hit] {
        guard let regex = Self.pattern(for: query) else { return [] }
        var hits: [Hit] = []
        for (index, chapter) in chapters.enumerated() {
            if Task.isCancelled || hits.count >= limit { break }
            hits += Self.hits(of: regex, in: chapter.text, chapter: index)
        }
        return Array(hits.prefix(limit))
    }

    static func pattern(for query: String) -> NSRegularExpression? {
        let words = query.split(whereSeparator: \.isWhitespace).map { word in
            NSRegularExpression.escapedPattern(for: String(word))
                .replacingOccurrences(of: "['\u{2018}\u{2019}]", with: "['\u{2018}\u{2019}]", options: .regularExpression)
                .replacingOccurrences(of: "[\"\u{201C}\u{201D}]", with: "[\"\u{201C}\u{201D}]", options: .regularExpression)
        }
        guard !words.isEmpty else { return nil }
        return try? NSRegularExpression(pattern: words.joined(separator: "\\s+"), options: .caseInsensitive)
    }

    static func hits(of regex: NSRegularExpression, in text: String, chapter: Int) -> [Hit] {
        let whole = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: whole.length)).map { match in
            let range = match.range
            let from = max(0, range.location - 50), to = min(whole.length, NSMaxRange(range) + 80)
            // Cut at whole characters, so an accent or emoji isn't split.
            let before = whole.rangeOfComposedCharacterSequences(for: NSRange(location: from, length: range.location - from))
            let after = whole.rangeOfComposedCharacterSequences(for: NSRange(location: NSMaxRange(range), length: to - NSMaxRange(range)))
            func tidy(_ range: NSRange) -> String {
                whole.substring(with: range).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            }
            return Hit(chapter: chapter, start: range.location, end: NSMaxRange(range), text: whole.substring(with: range),
                       before: range.location > from ? tidy(before) : "", after: to > NSMaxRange(range) ? tidy(after) : "")
        }
    }

    // MARK: EPUB

    private mutating func readEPUB(_ archive: ReaderArchive) throws {
        self.archive = archive
        guard let container = ReaderXML.parse(try archive.contents(of: "META-INF/container.xml")),
              let packagePath = container.find(where: { $0.name == "rootfile" })?.attributes["full-path"],
              let package = Self.xml(try archive.contents(of: packagePath)) else { throw ReaderArchive.Failure.notAnArchive }

        struct Item { var path: String; var type: String; var properties: Set<String> }
        var items: [String: Item] = [:]
        for item in package.first("manifest")?.all("item") ?? [] {
            guard let id = item.attributes["id"], let href = item.attributes["href"] else { continue }
            let resolved = Self.resolve(href, from: packagePath).path
            let path = archive.name(for: resolved) ?? resolved
            let type = item.attributes["media-type"] ?? Self.mime(forPath: path)
            items[id] = Item(path: path, type: type,
                             properties: Set((item.attributes["properties"] ?? "").split(separator: " ").map(String.init)))
            types[path] = type
        }

        let spine = package.first("spine")
        rightToLeft = spine?.attributes["page-progression-direction"] == "rtl"
        fixedLayout = package.first("metadata")?.all("meta").contains {
            $0.attributes["property"] == "rendition:layout" && $0.text == "pre-paginated"
        } ?? false

        let locked = Self.lockedFiles(in: archive)
        for reference in spine?.all("itemref") ?? [] {
            guard let item = reference.attributes["idref"].flatMap({ items[$0] }) else { continue }
            if locked.contains(item.path) { throw Failure.protected }
            if item.type.hasPrefix("image/") {
                addPicture(item.path)
            } else if let data = try? archive.contents(of: item.path) {
                let page = ReaderText.page(data)
                chapters.append(Chapter(path: item.path, text: page.text, heading: page.heading))
            }
        }

        let paths = Dictionary(chapters.enumerated().map { ($1.path, $0) }, uniquingKeysWith: { first, _ in first })
        if let nav = items.values.first(where: { $0.properties.contains("nav") }) {
            contents = readNavigation(nav.path, chapters: paths)
        }
        if contents.isEmpty {
            let ncx = spine?.attributes["toc"].flatMap { items[$0] } ?? items.values.first { $0.type == "application/x-dtbncx+xml" }
            if let ncx { contents = readNCX(ncx.path, chapters: paths) }
        }
    }

    /// An XML file that may use HTML's named entities.
    private static func xml(_ data: Data) -> ReaderXML? {
        let source = ReaderText.decode(data)
            .replacingOccurrences(of: #"^\s*<\?xml[^>]*\?>"#, with: "", options: .regularExpression)
        return ReaderXML.parse(Data(KepubConverter.replaceNamedEntities(source).utf8))
    }

    /// The files a shop's protection has encrypted. Fonts are often lightly scrambled too, which is not DRM: the
    /// book then shows in another font.
    private static func lockedFiles(in archive: ReaderArchive) -> Set<String> {
        guard let data = try? archive.contents(of: "META-INF/encryption.xml"), let root = ReaderXML.parse(data) else { return [] }
        var found: Set<String> = []
        func walk(_ element: ReaderXML) {
            if element.name == "CipherReference", let uri = element.attributes["URI"] {
                let path = uri.removingPercentEncoding ?? uri
                found.insert(archive.name(for: path) ?? path)
            }
            element.elements.forEach(walk)
        }
        walk(root)
        return found
    }

    private func readNavigation(_ path: String, chapters: [String: Int]) -> [Entry] {
        guard let data = try? archive?.contents(of: path), let root = Self.xml(data) else { return [] }
        let nav = root.find { $0.name == "nav" && ($0.attribute(local: "type") ?? "").split(separator: " ").contains("toc") }
            ?? root.find { $0.name == "nav" }
        guard let list = nav?.find(where: { $0.name == "ol" }) else { return [] }
        var entries: [Entry] = []
        func walk(_ list: ReaderXML, depth: Int) {
            for item in list.all("li") {
                if let link = item.first("a") ?? item.first("span")?.first("a"), let href = link.attributes["href"] {
                    let target = Self.resolve(href, from: path)
                    if let chapter = chapters[archive?.name(for: target.path) ?? target.path], !link.text.isEmpty {
                        entries.append(Entry(title: link.text, chapter: chapter, fragment: target.fragment, depth: depth))
                    }
                }
                if let inner = item.first("ol") { walk(inner, depth: depth + 1) }
            }
        }
        walk(list, depth: 0)
        return entries
    }

    private func readNCX(_ path: String, chapters: [String: Int]) -> [Entry] {
        guard let data = try? archive?.contents(of: path), let root = Self.xml(data) else { return [] }
        var entries: [Entry] = []
        func walk(_ element: ReaderXML, depth: Int) {
            for point in element.all("navPoint") {
                if let src = point.first("content")?.attributes["src"] {
                    let target = Self.resolve(src, from: path)
                    let title = point.first("navLabel")?.text ?? ""
                    if let chapter = chapters[archive?.name(for: target.path) ?? target.path], !title.isEmpty {
                        entries.append(Entry(title: title, chapter: chapter, fragment: target.fragment, depth: depth))
                    }
                }
                walk(point, depth: depth + 1)
            }
        }
        if let map = root.first("navMap") { walk(map, depth: 0) }
        return entries
    }

    // MARK: Made pages

    private mutating func addPage(_ body: String, text: String, heading: String?, bodyClass: String = "ns-made") {
        let path = "\(Self.own)page-\(chapters.count + 1).xhtml"
        let page = """
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title></title><style>
            .ns-made { font-family: ui-serif, Georgia, serif; line-height: 1.5; }
            .ns-made p { margin: 0; text-indent: 1.4em; } .ns-made h1, .ns-made h2, .ns-made h3, .ns-made h4 { margin: 1.4em 0 1em; text-align: center; }
            .ns-made h1 + p, .ns-made h2 + p, .ns-made h3 + p, .ns-made h4 + p, .ns-made .gap { text-indent: 0; }
            .ns-made .gap { margin-top: 1em; } .ns-made .author { text-align: right; font-style: italic; }
            .ns-made .stanza { margin: 1em 0 1em 2em; } .ns-made .stanza p { text-indent: 0; }
            .ns-made img { display: block; margin: 1em auto; }
            </style></head><body class="\(bodyClass)">\(body)</body></html>
            """
        // Taken from the page itself, so that places counted here and in the web view agree.
        let read = ReaderText.page(Data(page.utf8))
        made[path] = Resource(data: read.data, mime: read.mime)
        chapters.append(Chapter(path: path, text: text.isEmpty ? "" : read.text, heading: heading))
    }

    private mutating func addPicture(_ path: String) {
        let address = "/" + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path)
        addPage("<img src=\"\(ReaderText.escape(address))\" alt=\"\"/>", text: "", heading: nil, bodyClass: "ns-image")
    }

    // MARK: Comics

    private mutating func readComic(_ archive: ReaderArchive) throws {
        self.archive = archive
        isComic = true
        let kinds: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "bmp", "avif"]
        let pictures = archive.paths.filter { path in
            let name = path.split(separator: "/").last ?? ""
            return !path.contains("__MACOSX") && !name.hasPrefix(".") && kinds.contains(path.split(separator: ".").last?.lowercased() ?? "")
        }
        for picture in pictures.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) { addPicture(picture) }
        if let info = archive.paths.first(where: { $0.lowercased().hasSuffix("comicinfo.xml") }),
           let root = (try? archive.contents(of: info)).flatMap(ReaderXML.parse) {
            rightToLeft = root.first("Manga")?.text == "YesAndRightToLeft"
        }
    }

    // MARK: Plain text

    private mutating func readText(_ source: String) {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        // Paragraphs are set apart by blank lines and wrapped by hand, or else each is one long line.
        var paragraphs = lines.replacingOccurrences(of: "\n[ \t]*\n\\s*", with: "\u{0}", options: .regularExpression)
            .split(separator: "\u{0}").map(String.init)
        let count = lines.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
        if paragraphs.count * 20 < count { paragraphs = lines.split(separator: "\n").map(String.init) }

        var body = "", length = 0, heading: String?
        func isHeading(_ text: String) -> Bool {
            text.count <= 80 && text.range(of: #"^(chapter|part|book|prologue|epilogue|introduction|hoofdstuk|deel)\b(?!.*[,;]$)"#,
                                           options: [.regularExpression, .caseInsensitive]) != nil
        }
        for paragraph in paragraphs {
            // Characters that XML can't hold, such as the form feeds some files end their pages with.
            let clean = String(String.UnicodeScalarView(paragraph.unicodeScalars.filter { $0.value >= 32 || $0 == "\n" || $0 == "\t" }))
            let text = ReaderText.flat(clean)
            guard !text.isEmpty else { continue }
            let starts = isHeading(text)
            if length > 0, starts || length > 60_000 {
                addPage(body, text: "text", heading: heading)
                body = ""; length = 0; heading = nil
            }
            if starts { heading = text }
            body += starts ? "<h2>\(ReaderText.escape(text))</h2>\n" : "<p>\(ReaderText.escape(text))</p>\n"
            length += text.count
        }
        if length > 0 { addPage(body, text: "text", heading: heading) }
    }

    // MARK: FB2

    private mutating func readFB2(_ data: Data) throws {
        guard let root = ReaderXML.parse(data), root.name == "FictionBook" else { throw ReaderArchive.Failure.notAnArchive }
        for binary in root.all("binary") {
            guard let id = binary.attributes["id"], let data = Data(base64Encoded: binary.text, options: .ignoreUnknownCharacters)
            else { continue }
            made["\(Self.own)fb2/\(id)"] = Resource(data: data, mime: binary.attributes["content-type"] ?? Self.mime(forPath: id))
        }

        // Every top-level section is a chapter; notes are chapters at the end that links lead to.
        var parts: [ReaderXML] = []
        for body in root.all("body") {
            let sections = body.all("section")
            if sections.isEmpty || body.elements.contains(where: { $0.name != "section" }) { parts.append(body) }
            parts += sections
        }
        var homes: [String: Int] = [:]
        func collect(_ element: ReaderXML, into part: Int, isPart: Bool) {
            if let id = element.attributes["id"], homes[id] == nil { homes[id] = part }
            for child in element.elements where !(isPart && element.name == "body" && child.name == "section") {
                collect(child, into: part, isPart: false)
            }
        }
        for (index, part) in parts.enumerated() { collect(part, into: index, isPart: true) }

        func attributeID(_ element: ReaderXML) -> String {
            element.attributes["id"].map { " id=\"\(ReaderText.escape($0))\"" } ?? ""
        }
        var entries: [Entry] = []
        func render(_ element: ReaderXML, part: Int, depth: Int) -> String {
            func inside(_ deeper: Int = 0) -> String {
                element.children.map { child in
                    switch child {
                    case .text(let text): ReaderText.escape(text)
                    case .element(let element): render(element, part: part, depth: depth + deeper)
                    }
                }.joined()
            }
            let id = attributeID(element)
            switch element.name {
            case "p", "v": return "<p\(id)>\(inside())</p>\n"
            case "section":
                if let title = element.first("title")?.text, !title.isEmpty {
                    let anchor = element.attributes["id"] ?? "ns-section-\(entries.count)"
                    entries.append(Entry(title: title, chapter: part, fragment: anchor, depth: depth))
                    return "<div id=\"\(ReaderText.escape(anchor))\">\(inside(1))</div>\n"
                }
                return "<div\(id)>\(inside(1))</div>\n"
            case "title":
                let level = min(4, depth + 1)
                return "<h\(level)>\(element.all("p").map { ReaderText.escape($0.text) }.joined(separator: "<br/>"))</h\(level)>\n"
            case "subtitle": return "<h4\(id)>\(inside())</h4>\n"
            case "epigraph", "cite", "annotation": return "<blockquote\(id)>\(inside())</blockquote>\n"
            case "poem": return "<div\(id)>\(inside())</div>\n"
            case "stanza": return "<div class=\"stanza\">\(inside())</div>\n"
            case "text-author", "date": return "<p class=\"author\">\(inside())</p>\n"
            case "empty-line": return "<p class=\"gap\"><br/></p>\n"
            case "emphasis": return "<em>\(inside())</em>"
            case "strong": return "<strong>\(inside())</strong>"
            case "strikethrough": return "<s>\(inside())</s>"
            case "sub", "sup", "code", "table", "tr", "td", "th": return "<\(element.name)>\(inside())</\(element.name)>"
            case "image":
                guard let href = element.attribute(local: "href"), href.hasPrefix("#") else { return "" }
                let path = "\(Self.own)fb2/\(href.dropFirst())"
                return "<img alt=\"\" src=\"/\(ReaderText.escape(path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path))\"/>"
            case "a":
                guard let href = element.attribute(local: "href") else { return inside() }
                if href.hasPrefix("#") {
                    let target = String(href.dropFirst())
                    guard let home = homes[target] else { return inside() }
                    let fragment = target.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? target
                    return "<a href=\"/\(Self.own)page-\(home + 1).xhtml#\(ReaderText.escape(fragment))\">\(inside())</a>"
                }
                return "<a href=\"\(ReaderText.escape(href))\">\(inside())</a>"
            default: return inside()
            }
        }
        for (index, part) in parts.enumerated() {
            let html: String
            if part.name == "body" {
                html = part.elements.filter { $0.name != "section" }.map { render($0, part: index, depth: 0) }.joined()
            } else {
                html = render(part, part: index, depth: 0)
            }
            addPage(html, text: "text", heading: part.first("title")?.text)
        }
        contents = entries
    }
}
