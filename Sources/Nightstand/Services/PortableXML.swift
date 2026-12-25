import Foundation

/// A small read-only stand-in for Foundation's `XMLDocument`, which exists only on the Mac. It has the parts
/// Nightstand uses to read a book's details, under the same names, so the code that reads them is shared.
class PortableXMLNode {
    struct Options: OptionSet {
        let rawValue: Int
        /// Always the case here: nothing outside the document is ever loaded.
        static let nodeLoadExternalEntitiesNever = Options(rawValue: 1)
    }

    fileprivate(set) var children: [PortableXMLNode]?
    fileprivate(set) weak var parent: PortableXMLNode?

    /// The text of the node and everything inside it.
    var stringValue: String? { (children ?? []).compactMap(\.stringValue).joined() }
}

final class PortableXMLText: PortableXMLNode {
    fileprivate(set) var text: String
    fileprivate init(_ text: String) { self.text = text }
    override var stringValue: String? { text }
}

final class PortableXMLElement: PortableXMLNode {
    /// An attribute, shaped like the node Foundation gives for one.
    struct Attribute {
        let name: String
        let stringValue: String?
    }

    /// The name as written, with any prefix: "dc:title".
    let name: String?
    private let attributesByName: [String: String]

    fileprivate init(name: String, attributes: [String: String]) {
        self.name = name
        attributesByName = attributes
    }

    /// The name without its prefix: "title".
    var localName: String? { name?.split(separator: ":").last.map(String.init) }

    /// The prefix alone, "dc", or nil when there is none.
    var prefix: String? {
        guard let name, let colon = name.firstIndex(of: ":") else { return nil }
        return String(name[..<colon])
    }

    var attributes: [Attribute]? {
        attributesByName.sorted { $0.key < $1.key }.map { Attribute(name: $0.key, stringValue: $0.value) }
    }

    func attribute(forName name: String) -> Attribute? {
        attributesByName[name].map { Attribute(name: name, stringValue: $0) }
    }
}

final class PortableXMLDocument: PortableXMLNode {
    struct Malformed: LocalizedError {
        var errorDescription: String? { "The book's details could not be read." }
    }

    init(data: Data, options: Options = []) throws {
        super.init()
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        guard parser.parse(), let root = builder.root else { throw Malformed() }
        children = [root]
        root.parent = self
    }

    convenience init(contentsOf url: URL, options: Options = []) throws {
        try self.init(data: Data(contentsOf: url), options: options)
    }

    convenience init(xmlString: String, options: Options = []) throws {
        try self.init(data: Data(xmlString.utf8), options: options)
    }

    func rootElement() -> PortableXMLElement? { children?.first as? PortableXMLElement }

    /// Builds the tree as the parser reads through the document.
    private final class Builder: NSObject, XMLParserDelegate {
        var root: PortableXMLElement?
        private var open: [PortableXMLElement] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            let element = PortableXMLElement(name: name, attributes: attributes)
            if open.isEmpty { root = root ?? element } else { add(element) }
            open.append(element)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            _ = open.popLast()
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            // Text arrives in pieces; pieces that follow one another are one run.
            if let last = open.last?.children?.last as? PortableXMLText { last.text += string } else {
                add(PortableXMLText(string))
            }
        }

        func parser(_ parser: XMLParser, foundCDATA data: Data) {
            self.parser(parser, foundCharacters: String(decoding: data, as: UTF8.self))
        }

        private func add(_ node: PortableXMLNode) {
            guard let parent = open.last else { return }
            node.parent = parent
            parent.children = (parent.children ?? []) + [node]
        }
    }
}

#if !os(macOS)
typealias XMLNode = PortableXMLNode
typealias XMLElement = PortableXMLElement
typealias XMLDocument = PortableXMLDocument
#endif
