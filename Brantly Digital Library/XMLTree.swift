import Foundation

/// A minimal read-only XML tree for EPUB packages, XMP packets, and MARCXML records.
///
/// It replaces `XMLDocument`, which only exists on macOS. Elements are matched by local
/// name (the part after any namespace prefix), like XPath's `local-name()`. As with
/// `XMLDocument`'s defaults, whitespace-only text between elements is dropped and external
/// entities are never loaded.
nonisolated final class XMLTreeElement {
    enum Node {
        case element(XMLTreeElement)
        case text(String)
    }

    /// The qualified name as written, such as `dc:creator`.
    let name: String
    let attributes: [String: String]
    fileprivate(set) var nodes: [Node] = []

    var localName: String { name.split(separator: ":").last.map(String.init) ?? name }

    fileprivate init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    /// Parses `data` and returns the root element.
    static func parse(_ data: Data) throws -> XMLTreeElement {
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        let builder = XMLTreeBuilder()
        parser.delegate = builder
        guard parser.parse(), let root = builder.root else {
            throw parser.parserError ?? CocoaError(.fileReadCorruptFile)
        }
        return root
    }

    subscript(attribute: String) -> String? { attributes[attribute] }

    var elementChildren: [XMLTreeElement] {
        nodes.compactMap { if case .element(let element) = $0 { element } else { nil } }
    }

    /// Direct children whose local name is one of `names` (XPath `./*[local-name()=…]`).
    func children(_ names: String...) -> [XMLTreeElement] {
        elementChildren.filter { names.contains($0.localName) }
    }

    /// Descendants, excluding this element, whose local name is one of `names`, in document order.
    func descendants(_ names: String...) -> [XMLTreeElement] {
        var matches: [XMLTreeElement] = []
        for child in elementChildren { child.collect(Set(names), into: &matches) }
        return matches
    }

    /// This element and its descendants whose local name is one of `names`, in document order.
    /// From the root this is XPath `//*[local-name()=…]`.
    func all(_ names: String...) -> [XMLTreeElement] {
        var matches: [XMLTreeElement] = []
        collect(Set(names), into: &matches)
        return matches
    }

    /// The concatenated text of all descendants, like `XMLNode.stringValue`.
    var stringValue: String {
        nodes.map {
            switch $0 {
            case .element(let element): element.stringValue
            case .text(let text): text
            }
        }.joined()
    }

    private func collect(_ names: Set<String>, into matches: inout [XMLTreeElement]) {
        if names.contains(localName) { matches.append(self) }
        for child in elementChildren { child.collect(names, into: &matches) }
    }
}

private nonisolated final class XMLTreeBuilder: NSObject, XMLParserDelegate {
    private(set) var root: XMLTreeElement?
    private var stack: [XMLTreeElement] = []
    private var pendingText = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        flushText()
        let element = XMLTreeElement(name: elementName, attributes: attributeDict)
        if let parent = stack.last { parent.nodes.append(.element(element)) } else { root = element }
        stack.append(element)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        flushText()
        stack.removeLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        pendingText += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        pendingText += String(decoding: CDATABlock, as: UTF8.self)
    }

    /// Adds buffered text to the current element unless it is only whitespace between tags.
    private func flushText() {
        defer { pendingText = "" }
        guard let current = stack.last,
              !pendingText.allSatisfy(\.isWhitespace) else { return }
        current.nodes.append(.text(pendingText))
    }
}
