import Foundation

/// A small XML tree, built with `XMLParser` so that it works on every Apple platform (`XMLDocument` is macOS only).
/// Element names are kept without their namespace prefix; attribute names are kept as written.
final class ReaderXML {
    enum Child {
        case element(ReaderXML)
        case text(String)
    }

    let name: String
    let attributes: [String: String]
    fileprivate(set) var children: [Child] = []

    fileprivate init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    var elements: [ReaderXML] {
        children.compactMap { if case .element(let element) = $0 { element } else { nil } }
    }

    /// All the text inside, with runs of spaces and line breaks made one space.
    var text: String { ReaderText.flat(rawText) }

    private var rawText: String {
        children.map { child in
            switch child {
            case .element(let element): element.rawText
            case .text(let text): text
            }
        }.joined()
    }

    func first(_ name: String) -> ReaderXML? { elements.first { $0.name == name } }
    func all(_ name: String) -> [ReaderXML] { elements.filter { $0.name == name } }

    /// The first element with this name anywhere inside, itself included.
    func find(where matches: (ReaderXML) -> Bool) -> ReaderXML? {
        if matches(self) { return self }
        for element in elements {
            if let found = element.find(where: matches) { return found }
        }
        return nil
    }

    /// An attribute by its local name, whatever prefix the file uses ("l:href", "xlink:href").
    func attribute(local: String) -> String? {
        attributes[local] ?? attributes.first { $0.key.hasSuffix(":" + local) }?.value
    }

    static func parse(_ data: Data) -> ReaderXML? {
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        parser.parse()
        // A file that breaks off part-way still gives what came before the break.
        return builder.root
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var root: ReaderXML?
        private var stack: [ReaderXML] = []

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String]) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            let element = ReaderXML(name: local, attributes: attributeDict)
            if let parent = stack.last { parent.children.append(.element(element)) } else if root == nil { root = element }
            stack.append(element)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            _ = stack.popLast()
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            stack.last?.children.append(.text(string))
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            stack.last?.children.append(.text(String(decoding: CDATABlock, as: UTF8.self)))
        }
    }
}

/// Turns a chapter's file into something a web view can show, and into the plain text that search and places use.
enum ReaderText {
    struct Page {
        var data: Data
        var mime: String
        /// Every character of the body, in order, exactly as the page's own text nodes hold them.
        var text: String
        var heading: String?
    }

    static func flat(_ text: String) -> String {
        text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Text in whatever encoding it turns out to be: what the file says, UTF-8, UTF-16, or Western European.
    static func decode(_ data: Data) -> String {
        var text: String?
        let start = data.prefix(2)
        if start == Data([0xFF, 0xFE]) || start == Data([0xFE, 0xFF]) { text = String(data: data, encoding: .utf16) }
        if text == nil {
            let opening = String(decoding: data.prefix(200), as: UTF8.self)
            if let match = opening.range(of: #"encoding\s*=\s*["'][^"']+["']"#, options: .regularExpression) {
                let name = opening[match].split(whereSeparator: { "\"'".contains($0) }).last.map(String.init) ?? ""
                let encoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
                if encoding != kCFStringEncodingInvalidId, name.lowercased() != "utf-8" {
                    let converted = CFStringConvertEncodingToNSStringEncoding(encoding)
                    text = String(data: data, encoding: String.Encoding(rawValue: converted))
                }
            }
        }
        let result = text ?? String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252)
            ?? String(decoding: data, as: UTF8.self)
        return result.hasPrefix("\u{FEFF}") ? String(result.dropFirst()) : result
    }

    /// Prepares a chapter. Well-formed chapters are shown as the XHTML they are; the rest go through the
    /// web view's forgiving HTML reading instead of stopping at the first mistake.
    static func page(_ data: Data) -> Page {
        var source = decode(data)
        source = source.replacingOccurrences(of: #"^\s*<\?xml[^>]*\?>"#, with: "", options: .regularExpression)
        source = KepubConverter.replaceNamedEntities(source)

        let reader = BodyText()
        if reader.read(source), reader.isHTML {
            if !reader.hasNamespace, let tag = source.range(of: "<html", options: .caseInsensitive) {
                source.insert(contentsOf: " xmlns=\"http://www.w3.org/1999/xhtml\"", at: tag.upperBound)
            }
            return Page(data: Data(source.utf8), mime: "application/xhtml+xml", text: reader.text,
                        heading: reader.bestHeading)
        }

        // `<a id="x"/>` and `<title/>` end themselves in XHTML but not in HTML, where they'd swallow what follows.
        let void = "area|base|br|col|embed|hr|img|input|link|meta|source|track|wbr"
        source = source.replacingOccurrences(of: "(?i)<(?!(?:\(void))\\b)([a-z][a-z0-9]*)((?:\\s[^<>]*?)?)/>",
                                             with: "<$1$2></$1>", options: .regularExpression)
        if source.range(of: "<!doctype", options: .caseInsensitive) == nil { source = "<!DOCTYPE html>\n" + source }
        var body = source
        if let open = body.range(of: "<body[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            body = String(body[open.upperBound...])
        }
        body = body.replacingOccurrences(of: "(?is)<!--.*?-->|<head\\b.*?</head>", with: "", options: .regularExpression)
        return Page(data: Data(source.utf8), mime: "text/html", text: OPF.plainText(body), heading: nil)
    }

    /// Adds up the text of a page's body, the way the page's own text nodes hold it.
    private final class BodyText: NSObject, XMLParserDelegate {
        var text = ""
        var isHTML = false
        var hasNamespace = false
        private var depth = 0
        private var bodyDepth: Int?
        private var headingDepth: Int?
        private var heading = ""
        private var headings: [String] = []

        var bestHeading: String? { headings.first }

        func read(_ source: String) -> Bool {
            let parser = XMLParser(data: Data(source.utf8))
            parser.shouldProcessNamespaces = true
            parser.shouldResolveExternalEntities = false
            parser.delegate = self
            return parser.parse() && bodyDepth == -1
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String]) {
            depth += 1
            if depth == 1 {
                isHTML = elementName == "html"
                hasNamespace = namespaceURI?.isEmpty == false
            }
            if depth == 2, elementName == "body", bodyDepth == nil { bodyDepth = depth }
            if headingDepth == nil, headings.isEmpty, ["h1", "h2", "h3"].contains(elementName) {
                headingDepth = depth
                heading = ""
            }
            if headingDepth != nil, elementName == "br" { heading += " " }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            if headingDepth == depth {
                headingDepth = nil
                let title = ReaderText.flat(heading)
                if !title.isEmpty, title.count <= 120 { headings.append(title) }
            }
            // -1 says that the body was there and ended.
            if bodyDepth == depth { bodyDepth = -1 }
            depth -= 1
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if let bodyDepth, bodyDepth > 0 { text += string }
            if headingDepth != nil { heading += string }
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            self.parser(parser, foundCharacters: String(decoding: CDATABlock, as: UTF8.self))
        }
    }
}
