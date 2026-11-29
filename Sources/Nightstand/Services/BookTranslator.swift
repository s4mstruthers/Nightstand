import Foundation

// MARK: - Languages

struct TranslationLanguage: Identifiable, Hashable, Sendable {
    /// BCP 47 code, written into the book.
    var code: String
    /// The name in English, used in the instructions to Claude.
    var name: String
    /// The name in the language itself, used for the book's tag.
    var native: String
    var rightToLeft = false

    var id: String { code }

    static let turkish = TranslationLanguage(code: "tr", name: "Turkish", native: "Türkçe")

    static let all: [TranslationLanguage] = [
        TranslationLanguage(code: "ar", name: "Arabic", native: "العربية", rightToLeft: true),
        TranslationLanguage(code: "zh-Hans", name: "Chinese (Simplified)", native: "简体中文"),
        TranslationLanguage(code: "zh-Hant", name: "Chinese (Traditional)", native: "繁體中文"),
        TranslationLanguage(code: "cs", name: "Czech", native: "Čeština"),
        TranslationLanguage(code: "da", name: "Danish", native: "Dansk"),
        TranslationLanguage(code: "nl", name: "Dutch", native: "Nederlands"),
        TranslationLanguage(code: "en", name: "English", native: "English"),
        TranslationLanguage(code: "fi", name: "Finnish", native: "Suomi"),
        TranslationLanguage(code: "fr", name: "French", native: "Français"),
        TranslationLanguage(code: "de", name: "German", native: "Deutsch"),
        TranslationLanguage(code: "el", name: "Greek", native: "Ελληνικά"),
        TranslationLanguage(code: "he", name: "Hebrew", native: "עברית", rightToLeft: true),
        TranslationLanguage(code: "hi", name: "Hindi", native: "हिन्दी"),
        TranslationLanguage(code: "hu", name: "Hungarian", native: "Magyar"),
        TranslationLanguage(code: "id", name: "Indonesian", native: "Bahasa Indonesia"),
        TranslationLanguage(code: "it", name: "Italian", native: "Italiano"),
        TranslationLanguage(code: "ja", name: "Japanese", native: "日本語"),
        TranslationLanguage(code: "ko", name: "Korean", native: "한국어"),
        TranslationLanguage(code: "nb", name: "Norwegian", native: "Norsk"),
        TranslationLanguage(code: "fa", name: "Persian", native: "فارسی", rightToLeft: true),
        TranslationLanguage(code: "pl", name: "Polish", native: "Polski"),
        TranslationLanguage(code: "pt", name: "Portuguese", native: "Português"),
        TranslationLanguage(code: "ro", name: "Romanian", native: "Română"),
        TranslationLanguage(code: "ru", name: "Russian", native: "Русский"),
        TranslationLanguage(code: "es", name: "Spanish", native: "Español"),
        TranslationLanguage(code: "sv", name: "Swedish", native: "Svenska"),
        turkish,
        TranslationLanguage(code: "uk", name: "Ukrainian", native: "Українська"),
        TranslationLanguage(code: "vi", name: "Vietnamese", native: "Tiếng Việt"),
    ]

    static func named(_ code: String) -> TranslationLanguage? { all.first { $0.code == code } }

    /// The English name of a book's own language, from codes such as "en", "en-GB" or "eng".
    static func sourceName(_ code: String?) -> String? {
        guard let code, !code.isEmpty else { return nil }
        return Locale(identifier: "en").localizedString(forLanguageCode: code)
    }
}

// MARK: - Options

/// How long Claude thinks before writing: more thought, better choices, more cost.
enum TranslationEffort: String, Codable, CaseIterable, Identifiable, Sendable {
    case low, medium, high

    var id: String { rawValue }

    var label: String {
        switch self {
        case .low: "Quick"
        case .medium: "Balanced"
        case .high: "Thorough"
        }
    }

    /// Roughly how many tokens of thinking go with each token of the passage, for the estimate.
    var thinking: Double {
        switch self {
        case .low: 0.1
        case .medium: 0.3
        case .high: 0.6
        }
    }
}

/// The choices made before a translation starts.
struct TranslationOptions: Codable, Hashable, Sendable {
    var model: ClaudeModel = .opus
    var effort: TranslationEffort = .high
    /// Whether each passage is edited against the original after it is translated.
    var edit = true
    /// Whether the brief waits for the reader to check it, rather than being used as Claude drafts it.
    var checkBrief = true
    /// Whether each paragraph is followed by the original, in smaller grey type.
    var sideBySide = false
    /// Anything the reader wants the translator to know, in their own words.
    var instructions = ""
}

// MARK: - The brief

/// What the translation must keep the same throughout: the title, the voice, names and terms, and how
/// characters address each other. Claude drafts it from the whole book and the reader can change it.
struct TranslationBrief: Codable, Hashable, Sendable {
    struct Term: Codable, Hashable, Identifiable, Sendable {
        var id = UUID()
        var original: String
        var translation: String
        var note: String

        enum CodingKeys: String, CodingKey { case original, translation, note }
    }

    struct Address: Codable, Hashable, Identifiable, Sendable {
        var id = UUID()
        var between: String
        var form: String
        var note: String

        enum CodingKeys: String, CodingKey { case between, form, note }
    }

    var title: String
    var style: String
    var terms: [Term]
    var address: [Address]

    static let schema: [String: Any] = {
        func object(_ properties: [String]) -> [String: Any] {
            ["type": "object", "additionalProperties": false, "required": properties,
             "properties": Dictionary(uniqueKeysWithValues: properties.map { ($0, ["type": "string"]) })]
        }
        return [
            "type": "object", "additionalProperties": false,
            "required": ["title", "style", "terms", "address"],
            "properties": [
                "title": ["type": "string"],
                "style": ["type": "string"],
                "terms": ["type": "array", "items": object(["original", "translation", "note"])],
                "address": ["type": "array", "items": object(["between", "form", "note"])],
            ] as [String: Any],
        ]
    }()

    /// The brief as it is given to Claude with every passage.
    func rendered(language: TranslationLanguage) -> String {
        var lines = ["Title in \(language.name): \(title)", "", "Style:", style.trimmingCharacters(in: .whitespacesAndNewlines)]
        let terms = terms.filter { !$0.original.trimmingCharacters(in: .whitespaces).isEmpty }
        if !terms.isEmpty {
            lines += ["", "Names and terms (original → \(language.name)):"]
            lines += terms.map { term in
                let note = term.note.trimmingCharacters(in: .whitespaces)
                return "- \(term.original) → \(term.translation)" + (note.isEmpty ? "" : " (\(note))")
            }
        }
        let address = address.filter { !$0.between.trimmingCharacters(in: .whitespaces).isEmpty }
        if !address.isEmpty {
            lines += ["", "Forms of address:"]
            lines += address.map { entry in
                let note = entry.note.trimmingCharacters(in: .whitespaces)
                return "- \(entry.between): \(entry.form)" + (note.isEmpty ? "" : " (\(note))")
            }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Segments

/// One piece of text to translate: a paragraph, heading or similar, with its formatting replaced by numbered
/// tags (`<t1>…</t1>`, `<t2/>`) so Claude can move formatting with the words without touching the markup.
struct TranslationSegment: Codable, Hashable, Sendable {
    var id: String
    /// The text, XML-escaped, with formatting as numbered tags.
    var source: String
    /// How many numbered tags it has. A translation must use each exactly once.
    var tags: Int
    var plain: String
}

/// Finds the text in an XHTML chapter, turns it into segments, and puts translations back.
enum TranslationText {
    private static let skipped: Set<String> = ["head", "script", "style", "pre", "code", "svg", "math", "kbd",
                                               "samp", "rt", "rp", "noscript"]
    private static let blockNames: Set<String> = [
        "address", "article", "aside", "blockquote", "body", "caption", "center", "dd", "details", "div", "dl",
        "dt", "figcaption", "figure", "footer", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "main",
        "nav", "ol", "p", "section", "summary", "table", "tbody", "td", "tfoot", "th", "thead", "tr", "ul",
    ]
    /// Blocks repeated in the original language after their translation in a side-by-side book.
    private static let repeatable: Set<String> = ["p", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "div",
                                                  "figcaption"]

    enum Target {
        case element(XMLElement)
        case text(XMLNode)
    }

    struct Tag {
        var shell: XMLElement
        var empty: Bool
    }

    private static func name(_ element: XMLElement) -> String { element.localName?.lowercased() ?? "" }

    /// Parses a chapter and takes away Kobo's sentence spans and wrappers, so a KEPUB reads as an EPUB.
    static func parse(_ data: Data) -> (doc: XMLDocument, body: XMLElement)? {
        guard let source = String(data: data, encoding: .utf8),
              let doc = try? XMLDocument(xmlString: KepubConverter.replaceNamedEntities(source),
                                         options: [.nodePreserveWhitespace, .nodeLoadExternalEntitiesNever]),
              let html = doc.rootElement(),
              let body = html.elementChildren.first(where: { name($0) == "body" })
        else { return nil }
        if source.contains("koboSpan") || source.contains("book-columns") {
            removeKoboMarkup(from: html)
        }
        return (doc, body)
    }

    private static func removeKoboMarkup(from html: XMLElement) {
        func walk(_ element: XMLElement) {
            for child in element.elementChildren {
                walk(child)
                let isSpan = name(child) == "span" && child.attr("class") == "koboSpan"
                let isWrapper = name(child) == "div" && ["book-columns", "book-inner"].contains(child.attr("id") ?? "")
                if isSpan || isWrapper { unwrap(child) }
                if name(child) == "style", child.attr("id") == "kobo-style" { child.detach() }
            }
        }
        walk(html)
    }

    private static func unwrap(_ element: XMLElement) {
        guard let parent = element.parent as? XMLElement else { return }
        let index = element.index
        let children = element.children ?? []
        children.forEach { $0.detach() }
        element.detach()
        parent.insertChildren(children, at: index)
    }

    private static func hasLetters(_ node: XMLNode) -> Bool {
        (node.stringValue ?? "").contains { $0.isLetter }
    }

    private static func containsBlock(_ element: XMLElement) -> Bool {
        element.elementChildren.contains { blockNames.contains(name($0)) || containsBlock($0) }
    }

    /// The places in the chapter that are translated, in reading order. Text with no letters in it (page
    /// numbers, "* * *") is left alone.
    static func targets(in body: XMLElement) -> [Target] {
        var found: [Target] = []
        func collect(_ element: XMLElement) {
            if skipped.contains(name(element)) { return }
            guard containsBlock(element) else {
                if hasLetters(element) { found.append(.element(element)) }
                return
            }
            for child in element.children ?? [] {
                if let child = child as? XMLElement {
                    if skipped.contains(name(child)) { continue }
                    if blockNames.contains(name(child)) || containsBlock(child) {
                        collect(child)
                    } else if hasLetters(child) {
                        found.append(.element(child))
                    }
                } else if child.kind == .text, hasLetters(child) {
                    found.append(.text(child))
                }
            }
        }
        collect(body)
        return found
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func collapse(_ text: String) -> String {
        text.replacingOccurrences(of: "[ \t\r\n]+", with: " ", options: .regularExpression)
    }

    /// An element's content as a fragment with numbered tags, and the tags' elements without their content.
    static func encode(_ element: XMLElement) -> (fragment: String, tags: [Tag]) {
        var tags: [Tag] = []
        func walk(_ node: XMLNode) -> String {
            var out = ""
            for child in node.children ?? [] {
                if child.kind == .text {
                    out += escape(collapse(child.stringValue ?? ""))
                } else if let element = child as? XMLElement {
                    let shell = element.copy() as! XMLElement
                    shell.setChildren(nil)
                    tags.append(Tag(shell: shell, empty: false))
                    let number = tags.count
                    let inner = walk(element)
                    tags[number - 1].empty = inner.isEmpty
                    out += inner.isEmpty ? "<t\(number)/>" : "<t\(number)>\(inner)</t\(number)>"
                }
            }
            return out
        }
        let fragment = walk(element).trimmingCharacters(in: .whitespaces)
        return (fragment, tags)
    }

    private static func plain(of node: XMLNode) -> String {
        collapse(node.stringValue ?? "").trimmingCharacters(in: .whitespaces)
    }

    /// The segments of one chapter. `prefix` makes the ids unique in the book.
    static func segments(in data: Data, prefix: String) -> [TranslationSegment] {
        guard let (_, body) = parse(data) else { return [] }
        return targets(in: body).enumerated().map { index, target in
            let id = "\(prefix)-\(index)"
            switch target {
            case .element(let element):
                let (fragment, tags) = encode(element)
                return TranslationSegment(id: id, source: fragment, tags: tags.count, plain: plain(of: element))
            case .text(let node):
                let text = plain(of: node)
                return TranslationSegment(id: id, source: escape(text), tags: 0, plain: text)
            }
        }
    }

    /// Escapes ampersands that don't start an entity, which Claude sometimes leaves bare.
    private static func repairAmpersands(_ text: String) -> String {
        text.replacingOccurrences(of: "&(?!(#[0-9]+|#x[0-9a-fA-F]+|[A-Za-z][A-Za-z0-9]*);)", with: "&amp;",
                                  options: .regularExpression)
    }

    private static func wrapper(for fragment: String) -> XMLElement? {
        let cleaned = repairAmpersands(KepubConverter.replaceNamedEntities(fragment))
        return try? XMLElement(xmlString: "<s>\(cleaned)</s>")
    }

    /// True when a translated fragment is well formed and uses each of the segment's tags exactly once.
    static func isValid(_ fragment: String, tags count: Int) -> Bool {
        guard let wrapper = wrapper(for: fragment) else { return false }
        var seen = Set<Int>()
        func walk(_ element: XMLElement) -> Bool {
            for child in element.elementChildren {
                guard let name = child.name, name.hasPrefix("t"), let number = Int(name.dropFirst()),
                      (1...max(1, count)).contains(number), count > 0, seen.insert(number).inserted,
                      walk(child) else { return false }
            }
            return true
        }
        return walk(wrapper) && seen.count == count
    }

    /// Turns a translated fragment back into nodes, with the original elements in place of the numbered tags.
    /// Leniently, a tag Claude dropped is left out (or, for an empty one such as an anchor, put at the
    /// start) and one it made up is ignored. Nil when the fragment isn't well formed.
    static func decode(_ fragment: String, tags: [Tag]) -> [XMLNode]? {
        guard let wrapper = wrapper(for: fragment) else { return nil }
        var used = Set<Int>()
        func build(_ node: XMLNode) -> [XMLNode] {
            var result: [XMLNode] = []
            for child in node.children ?? [] {
                if child.kind == .text {
                    result.append(XMLNode.text(withStringValue: child.stringValue ?? "") as! XMLNode)
                } else if let element = child as? XMLElement {
                    let inner = build(element)
                    if let name = element.name, name.hasPrefix("t"), let number = Int(name.dropFirst()),
                       (1...max(1, tags.count)).contains(number), !tags.isEmpty, used.insert(number).inserted {
                        let shell = tags[number - 1].shell.copy() as! XMLElement
                        inner.forEach(shell.addChild)
                        result.append(shell)
                    } else {
                        result += inner
                    }
                }
            }
            return result
        }
        var nodes = build(wrapper)
        let missing = tags.indices.filter { !used.contains($0 + 1) && tags[$0].empty }
        nodes.insert(contentsOf: missing.map { tags[$0].shell.copy() as! XMLNode }, at: 0)
        return nodes
    }

    /// Plain text of a fragment, for places that hold no formatting.
    static func plainText(of fragment: String) -> String {
        wrapper(for: fragment).map { plain(of: $0) } ?? OPF.plainText(fragment)
    }

    private static func removeIDs(_ element: XMLElement) {
        element.removeAttribute(forName: "id")
        element.elementChildren.forEach(removeIDs)
    }

    /// Writes translations into a chapter. With `sideBySide`, each paragraph is followed by the original in
    /// smaller grey type. Nil when the chapter can't be parsed.
    static func apply(_ translations: [String: String], to data: Data, prefix: String,
                      language: TranslationLanguage, sideBySide: Bool) -> Data? {
        guard let (doc, body) = parse(data), let html = doc.rootElement() else { return nil }
        for (index, target) in targets(in: body).enumerated() {
            guard let fragment = translations["\(prefix)-\(index)"] else { continue }
            switch target {
            case .element(let element):
                let original = element.copy() as! XMLElement
                let (_, tags) = encode(element)
                let nodes = decode(fragment, tags: tags)
                    ?? [XMLNode.text(withStringValue: plainText(of: fragment)) as! XMLNode]
                element.setChildren(nodes)
                if sideBySide, repeatable.contains(name(element)), let parent = element.parent as? XMLElement {
                    removeIDs(original)
                    original.setAttr("class", ((original.attr("class") ?? "") + " nightstand-original")
                        .trimmingCharacters(in: .whitespaces))
                    original.setAttr("style", "color: #666666; font-size: 0.9em;")
                    parent.insertChild(original, at: element.index + 1)
                }
            case .text(let node):
                let text = node.stringValue ?? ""
                let leading = text.prefix { $0.isWhitespace }
                let trailing = String(text.reversed().prefix { $0.isWhitespace }.reversed())
                node.stringValue = leading + plainText(of: fragment) + trailing
            }
        }
        html.setAttr("lang", language.code)
        html.setAttr("xml:lang", language.code)
        if language.rightToLeft { html.setAttr("dir", "rtl") }
        return doc.xmlData(options: [.nodePreserveWhitespace])
    }
}

// MARK: - The book's text

/// Everything to translate in a book, in reading order, and the whole text for Claude to keep in mind.
struct TranslationSource: Sendable {
    var segments: [TranslationSegment]
    /// The book as plain text, chapter after chapter.
    var text: String
    /// Where each segment starts in `text`, in UTF-16 units.
    var offsets: [String: Int]

    var characters: Int { segments.reduce(0) { $0 + $1.source.count } }

    /// Books longer than this (about 650,000 tokens) are given to Claude in overlapping windows.
    static let contextLimit = 2_400_000

    static func load(_ epub: URL) throws -> TranslationSource {
        let extracted = try ExtractedEPUB(extracting: epub)
        defer { extracted.cleanup() }
        var segments: [TranslationSegment] = []
        var chapters: [String] = []
        var offsets: [String: Int] = [:]
        var length = 0
        for (index, document) in extracted.readingOrder.enumerated() {
            guard let data = try? Data(contentsOf: document.url) else { continue }
            let found = TranslationText.segments(in: data, prefix: "d\(index)")
            guard !found.isEmpty else { continue }
            if !chapters.isEmpty { length += 3 }
            var paragraphs: [String] = []
            for segment in found {
                if !paragraphs.isEmpty { length += 2 }
                offsets[segment.id] = length
                paragraphs.append(segment.plain)
                length += (segment.plain as NSString).length
            }
            chapters.append(paragraphs.joined(separator: "\n\n"))
            segments += found
        }
        if let ncx = extracted.ncxURL, let data = try? Data(contentsOf: ncx) {
            segments += NCXText.segments(in: data)
        }
        return TranslationSource(segments: segments, text: chapters.joined(separator: "\n\n\n"), offsets: offsets)
    }

    /// The text given to Claude with a passage: the whole book, or for a very long book a window around
    /// the passage. Windows start at fixed places so neighbouring passages share one and it stays cached.
    func context(around segment: TranslationSegment?) -> String {
        let all = text as NSString
        guard all.length > Self.contextLimit else { return text }
        let step = Self.contextLimit / 4
        let offset = segment.flatMap { offsets[$0.id] } ?? 0
        let start = max(0, (offset / step - 1) * step)
        let length = min(all.length - start, Self.contextLimit)
        return all.substring(with: NSRange(location: start, length: length))
    }

    /// Passages of whole segments, each up to about `limit` characters, in reading order.
    func chunks(limit: Int = 14_000) -> [[TranslationSegment]] {
        var chunks: [[TranslationSegment]] = []
        var current: [TranslationSegment] = []
        var size = 0
        for segment in segments {
            if !current.isEmpty, size + segment.source.count > limit {
                chunks.append(current)
                current = []
                size = 0
            }
            current.append(segment)
            size += segment.source.count
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    /// A rough range for what translating and editing the book will cost, in US dollars.
    static func estimate(characters: Int, options: TranslationOptions) -> ClosedRange<Double> {
        let model = options.model
        let thinking = options.effort.thinking
        let tokens = Double(characters) / 3.6
        let passages = Double(max(1, characters / 14_000))
        let passage = tokens / passages
        // The book (or, for a very long one, a window of it) and the brief go with every request.
        let context = min(tokens, Double(contextLimit) / 3.6) + 4000

        // Reading the book to draft the brief, and caching it again when the translation starts.
        var cost = model.cost(of: TokenUsage(cacheWrite: Int(context), output: Int(6000 + context * thinking * 0.1)))
        cost += model.cost(of: TokenUsage(cacheWrite: Int(context)))
        // Each passage: translated text runs about 1.6 times the original's tokens, plus the thinking.
        cost += model.cost(of: TokenUsage(input: Int(passage), cacheRead: Int(context),
                                          output: Int(passage * (1.6 + thinking)))) * passages
        if options.edit {
            // The original with its draft, and the editor's changes.
            cost += model.cost(of: TokenUsage(input: Int(passage * 2.6), cacheRead: Int(context),
                                              output: Int(passage * (0.4 + thinking)))) * passages
        }
        return (cost * 0.7)...(cost * 1.4)
    }
}

/// The table of contents of an EPUB 2 (`toc.ncx`), whose chapter titles show in the reader's contents.
enum NCXText {
    private static func labels(in doc: XMLDocument) -> [XMLElement] {
        var found: [XMLElement] = []
        func walk(_ element: XMLElement) {
            if element.localName == "navLabel" {
                found += element.elementChildren.filter { $0.localName == "text" }
                return
            }
            element.elementChildren.forEach(walk)
        }
        if let root = doc.rootElement() {
            root.elementChildren.filter { $0.localName == "navMap" }.forEach(walk)
        }
        return found
    }

    static func segments(in data: Data) -> [TranslationSegment] {
        guard let doc = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]) else { return [] }
        return labels(in: doc).enumerated().compactMap { index, label in
            let text = (label.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.contains(where: \.isLetter) else { return nil }
            return TranslationSegment(id: "toc-\(index)", source: TranslationText.escape(text), tags: 0, plain: text)
        }
    }

    static func apply(_ translations: [String: String], to data: Data, title: String) -> Data? {
        guard let doc = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]) else { return nil }
        for (index, label) in labels(in: doc).enumerated() {
            if let fragment = translations["toc-\(index)"] {
                label.stringValue = TranslationText.plainText(of: fragment)
            }
        }
        if let docTitle = doc.rootElement()?.child("docTitle")?.child("text"), !title.isEmpty {
            docTitle.stringValue = title
        }
        return doc.xmlData()
    }
}

extension ExtractedEPUB {
    /// The chapters in reading order: the spine first, then any other pages (such as the contents page).
    var readingOrder: [(href: String, url: URL)] {
        let documents = contentDocuments
        let items = package?.child("manifest")?.children(named: "item") ?? []
        let hrefByID = Dictionary(items.compactMap { item in item.attr("id").map { ($0, item.attr("href") ?? "") } },
                                  uniquingKeysWith: { first, _ in first })
        let spine = (package?.child("spine")?.children(named: "itemref") ?? []).compactMap { $0.attr("idref") }
        var ordered: [(href: String, url: URL)] = []
        var seen = Set<String>()
        for id in spine {
            guard let href = hrefByID[id], let document = documents.first(where: { $0.href == href }),
                  seen.insert(href).inserted else { continue }
            ordered.append(document)
        }
        return ordered + documents.filter { !seen.contains($0.href) }
    }

    var ncxURL: URL? {
        let items = package?.child("manifest")?.children(named: "item") ?? []
        guard let href = items.first(where: { $0.attr("media-type") == "application/x-dtbncx+xml" })?.attr("href")
        else { return nil }
        return root.appending(path: OPF.resolve(href, relativeTo: opfPath))
    }

    /// Sets the book's language, replacing the one it had.
    func setLanguage(_ language: TranslationLanguage) {
        guard let package, let md = package.child("metadata") else { return }
        if let existing = md.child("language") {
            existing.stringValue = language.code
        } else {
            let prefix = md.resolvePrefix(forNamespaceURI: OPF.dcURI).flatMap { $0.isEmpty ? nil : $0 } ?? "dc"
            let element = XMLElement(name: "\(prefix):language", uri: OPF.dcURI)
            element.stringValue = language.code
            md.addChild(element)
        }
        if language.rightToLeft { package.child("spine")?.setAttr("page-progression-direction", "rtl") }
    }
}

// MARK: - Talking to Claude

/// The prompts, and turning Claude's replies back into segments.
struct BookTranslator: Sendable {
    let client: ClaudeClient
    let source: TranslationSource
    let book: Book
    let language: TranslationLanguage
    var effort: TranslationEffort = .high
    /// The reader's own instructions for the translator.
    var instructions = ""

    private var wishes: String? {
        let text = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private var sourceLanguage: String { TranslationLanguage.sourceName(book.language) ?? "its original language" }

    private func system(around segment: TranslationSegment?, brief: TranslationBrief?) -> [ClaudeClient.SystemBlock] {
        let author = book.authors.isEmpty ? "" : " by \(book.authors.joined(separator: ", "))"
        var blocks = [
            ClaudeClient.SystemBlock(text: """
            You are translating a book, “\(book.title)”\(author), from \(sourceLanguage) into \(language.name): \
            the complete book, for people who will read it as an ebook in \(language.name). The full original \
            text follows, so you can keep the whole book in mind as you work: who is speaking, what has been set \
            up, how each character talks, and what a phrase will come to mean later.
            """),
            ClaudeClient.SystemBlock(text: "<book>\n\(source.context(around: segment))\n</book>", cached: true),
        ]
        if let brief {
            blocks.append(ClaudeClient.SystemBlock(text: """
            # How to translate

            Translate as an accomplished literary translator would for a published \(language.name) edition. Be \
            faithful to the meaning, tone and voice of the original, and write prose that reads naturally to a \
            native \(language.name) reader, not word for word. Keep the author's paragraphing and the order of \
            what happens. Don't add explanations, summarise, soften or censor anything. Find \(language.name) \
            equivalents for idioms, jokes and wordplay that work the way the original's do. Use the conventions \
            of \(language.name) books for punctuation, dialogue and numbers.

            Follow the brief below in every passage, so names, terms and forms of address stay the same \
            throughout the book.\(wishes.map { "\n\nThe reader has asked for this, which comes first:\n\($0)" } ?? "")

            # Brief

            \(brief.rendered(language: language))

            # Format

            The text comes in segments such as <segment id="d3-12">…</segment>. A segment is one paragraph, \
            heading or similar piece of a page. Inside a segment, tags such as <t1>…</t1> mark formatting such \
            as italics or links, and tags such as <t2/> mark things such as line breaks or images. Keep every \
            tag, exactly once, around the words it belongs to in your translation, moving it wherever \
            \(language.name) word order needs. Write & as &amp; and < as &lt;.
            """, cached: true))
        }
        return blocks
    }

    // MARK: Brief

    func prepareBrief() async throws -> (TranslationBrief, TokenUsage) {
        let formal = """
        If \(language.name) has a familiar and a formal “you” (as Turkish has sen and siz, or French tu and vous), \
        list each important pair of characters and the form each uses with the other, noting where it changes \
        in the story. Otherwise leave this list empty.
        """
        let request = """
        Before the translation starts, read the whole book and prepare the brief that every passage will be \
        translated to, so the book reads as one consistent translation.

        - title: the book's title in \(language.name), as a publisher there would give it.
        - style: a short guide to the voice and register of the book and its narrator, the period, and how \
        to handle dialect, slang, swearing, measurements and the punctuation of dialogue in \(language.name).
        - terms: names of people, places and organisations, invented words, titles and ranks, recurring \
        phrases and anything else that must be rendered the same way every time, each with its \
        \(language.name) form (often unchanged for names; say when one should be adapted or transliterated) \
        and a note where it helps. Include everything important, up to about 150 entries.
        - address: \(formal)
        \(wishes.map { "\nThe reader has asked for this; let it shape the brief:\n\($0)" } ?? "")
        """
        let reply = try await client.send(system: system(around: nil, brief: nil), user: request,
                                          effort: effort.rawValue,
                                          schema: TranslationBrief.schema)
        guard let data = reply.text.data(using: .utf8),
              let brief = try? JSONDecoder().decode(TranslationBrief.self, from: data) else {
            throw ClaudeClient.Failure.server("Claude's brief couldn't be read. Try again.")
        }
        return (brief, reply.usage)
    }

    // MARK: Passages

    struct Result: Sendable {
        var translations: [String: String] = [:]
        /// Segments left in the original language because Claude declined them.
        var declined: Set<String> = []
        var usage = TokenUsage()
    }

    static func render(_ segments: [TranslationSegment]) -> String {
        segments.map { "<segment id=\"\($0.id)\">\($0.source)</segment>" }.joined(separator: "\n\n")
    }

    /// The segments in a reply, by id.
    static func parse(_ reply: String) -> [String: String] {
        let pattern = try! NSRegularExpression(pattern: "<segment id=\"([^\"]+)\">(.*?)</segment>",
                                               options: [.dotMatchesLineSeparators])
        let text = reply as NSString
        var found: [String: String] = [:]
        for match in pattern.matches(in: reply, range: NSRange(location: 0, length: text.length)) {
            found[text.substring(with: match.range(at: 1))] = text.substring(with: match.range(at: 2))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return found
    }

    /// Translates a passage. A passage Claude declines or that runs too long is split and tried in halves,
    /// so only what Claude won't translate stays in the original.
    func translate(_ segments: [TranslationSegment], brief: TranslationBrief) async throws -> Result {
        var result = Result()
        do {
            let request = """
            Translate these segments into \(language.name). Reply with every segment translated, in the same \
            format, each id exactly once, and nothing else.

            \(Self.render(segments))
            """
            let reply = try await client.send(system: system(around: segments.first, brief: brief), user: request,
                                              effort: effort.rawValue)
            result.usage = reply.usage
            let found = Self.parse(reply.text)
            var retry: [TranslationSegment] = []
            for segment in segments {
                if let text = found[segment.id], TranslationText.isValid(text, tags: segment.tags) {
                    result.translations[segment.id] = text
                } else {
                    retry.append(segment)
                }
            }
            // Missing segments, or ones whose tags went astray, get one more try on their own.
            if !retry.isEmpty {
                let request = """
                Translate these segments into \(language.name). Reply with every segment translated, in the same \
                format, each id exactly once, and nothing else. Keep every numbered tag exactly once.

                \(Self.render(retry))
                """
                let again = try await client.send(system: system(around: retry.first, brief: brief), user: request,
                                                  effort: effort.rawValue)
                result.usage = result.usage + again.usage
                let second = Self.parse(again.text)
                for segment in retry {
                    // A second attempt with a tag astray is still kept: the text matters more than a tag.
                    if let text = second[segment.id] ?? found[segment.id] {
                        result.translations[segment.id] = text
                    } else {
                        result.declined.insert(segment.id)
                    }
                }
            }
        } catch let failure as ClaudeClient.Failure where failure == .refused || failure == .truncated {
            guard segments.count > 1 else {
                result.declined = Set(segments.map(\.id))
                return result
            }
            let half = segments.count / 2
            let first = try await translate(Array(segments[..<half]), brief: brief)
            let second = try await translate(Array(segments[half...]), brief: brief)
            result.translations = first.translations.merging(second.translations) { a, _ in a }
            result.declined = first.declined.union(second.declined)
            result.usage = result.usage + first.usage + second.usage
        }
        return result
    }

    /// Edits a passage's draft against the original. Returns only the segments the editor changed.
    func review(_ segments: [TranslationSegment], drafts: [String: String], brief: TranslationBrief) async throws -> Result {
        let pairs = segments.compactMap { segment -> String? in
            guard let draft = drafts[segment.id] else { return nil }
            return "<original id=\"\(segment.id)\">\(segment.source)</original>\n<draft id=\"\(segment.id)\">\(draft)</draft>"
        }
        var result = Result()
        guard !pairs.isEmpty else { return result }
        do {
            let request = """
            Below is the original of each segment of a passage and a draft translation of it into \
            \(language.name). Edit the drafts as a careful editor fluent in both languages, who knows the whole \
            book: correct mistranslations, omissions and anything that departs from the brief, and make anything \
            stiff, literal or unidiomatic read naturally to a native reader, while staying true to the \
            original. Leave what is already good alone.

            Reply with only the segments you changed, each one complete, as <segment id="…">…</segment>, and \
            nothing else. If nothing needs changing, reply with <unchanged/>.

            \(pairs.joined(separator: "\n\n"))
            """
            let reply = try await client.send(system: system(around: segments.first, brief: brief), user: request,
                                              effort: effort.rawValue)
            result.usage = reply.usage
            for segment in segments {
                if let text = Self.parse(reply.text)[segment.id], TranslationText.isValid(text, tags: segment.tags) {
                    result.translations[segment.id] = text
                }
            }
        } catch let failure as ClaudeClient.Failure where failure == .refused || failure == .truncated {
            // The draft stands; a long passage is edited in halves.
            guard failure == .truncated, segments.count > 1 else { return result }
            let half = segments.count / 2
            let first = try await review(Array(segments[..<half]), drafts: drafts, brief: brief)
            let second = try await review(Array(segments[half...]), drafts: drafts, brief: brief)
            result.translations = first.translations.merging(second.translations) { a, _ in a }
            result.usage = first.usage + second.usage
        }
        return result
    }

    // MARK: Building the book

    /// Writes the translated EPUB. Segments without a translation stay as they were.
    static func build(source: URL, translations: [String: String], title: String, language: TranslationLanguage,
                      sideBySide: Bool, to destination: URL) throws {
        let epub = try ExtractedEPUB(extracting: source)
        defer { epub.cleanup() }
        for (index, document) in epub.readingOrder.enumerated() {
            guard let data = try? Data(contentsOf: document.url),
                  let translated = TranslationText.apply(translations, to: data, prefix: "d\(index)",
                                                         language: language, sideBySide: sideBySide)
            else { continue }
            try translated.write(to: document.url)
        }
        if let ncx = epub.ncxURL, let data = try? Data(contentsOf: ncx),
           let translated = NCXText.apply(translations, to: data, title: title) {
            try translated.write(to: ncx)
        }
        if let md = epub.package?.child("metadata"), let existing = md.child("title") {
            existing.stringValue = title
        }
        epub.setLanguage(language)
        try epub.pack(to: destination)
    }
}
