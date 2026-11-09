import Foundation
import JavaScriptCore

nonisolated enum CitationEngineError: LocalizedError {
    case missingResource(String)
    case unknownStyle(String)
    case missingParent(String)
    case script(String)

    var errorDescription: String? {
        switch self {
        case .missingResource(let name): "The citation engine is missing \(name)."
        case .unknownStyle(let id): "The citation style “\(id)” is not available."
        case .missingParent(let id): "This dependent style requires “\(id)”, which is not bundled."
        case .script(let message): message
        }
    }
}

/// Renders CSL citations and bibliographies with citeproc-js in JavaScriptCore.
///
/// Bundled styles come from `CSLStyleIndex.json` and `CSLStyles.bin`, written by
/// `WordAddIn/scripts/export-app-resources.mjs`. Imported `.csl` files are kept in
/// Application Support. An actor keeps the single JavaScript context off the main thread.
actor CitationEngine {
    nonisolated struct StyleInfo: Codable, Sendable, Equatable {
        var id: String
        var title: String
        var mode: String
        var imported: Bool
        var popular: Bool
    }

    private nonisolated struct IndexEntry: Decodable, Sendable {
        var id: String
        var title: String
        var mode: String
        var locale: String
        var popular: Bool
        var offset: Int
        var length: Int
    }

    private nonisolated struct ParsedStyle: Decodable, Sendable {
        var title: String
        var declaredID: String
        var parentID: String?
        var mode: String?
        var locale: String?
    }

    private struct ImportedStyle {
        var info: StyleInfo
        var nodeJSON: String
        var parentID: String?
        var locale: String?
    }

    /// Style names saved by earlier versions of Brantly Cite.
    static let legacyStyleIDs = [
        "APA 7": "apa",
        "Chicago 17 (bibliography)": "chicago-notes-bibliography-17th-edition",
        "MLA 9": "modern-language-association",
        "Harvard (Cite Them Right)": "harvard-cite-them-right",
        "IEEE": "ieee",
        "Vancouver": "nlm-citation-sequence"
    ]

    static let shared = CitationEngine()

    private let resources: [URL]
    private let userStyleDirectory: URL
    private var context: JSContext?
    private var index: [IndexEntry] = []
    private var indexByID: [String: IndexEntry] = [:]
    private var styleData: Data?
    private var imported: [String: ImportedStyle] = [:]

    /// - Parameters:
    ///   - resources: Directories searched for bundled engine files.
    ///   - userStyleDirectory: Where imported `.csl` files are stored.
    init(resources: [URL]? = nil, userStyleDirectory: URL? = nil) {
        let bundle = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        self.resources = resources ?? [bundle, bundle.appendingPathComponent("BrantlyCite")]
        self.userStyleDirectory = userStyleDirectory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Brantly Cite/Styles", isDirectory: true)
    }

    // MARK: Styles

    func styles() throws -> [StyleInfo] {
        try prepare()
        let bundled = index.map(Self.info)
        let userStyles = imported.values.map(\.info).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        // Imported styles follow the popular ones so they are visible before searching.
        let popularCount = bundled.prefix { $0.popular }.count
        return Array(bundled.prefix(popularCount)) + userStyles + bundled.dropFirst(popularCount)
    }

    func styleInfo(_ requestedID: String) throws -> StyleInfo {
        try prepare()
        let id = Self.legacyStyleIDs[requestedID] ?? requestedID
        if let style = imported[id] { return style.info }
        guard let entry = indexByID[id] else { throw CitationEngineError.unknownStyle(id) }
        return Self.info(entry)
    }

    /// Validates and stores a user-supplied `.csl` file. Dependent journal styles are accepted
    /// when their parent is bundled.
    func importStyle(xml: String) throws -> StyleInfo {
        try prepare()
        let parsed = try parse(xml)
        let slug = Self.slug(parsed.style.declaredID.isEmpty ? parsed.style.title : parsed.style.declaredID)
        let id = "user-" + (slug.isEmpty ? UUID().uuidString.lowercased() : String(slug.prefix(90)))
        let style = try makeImported(id: id, parsed: parsed.style, nodeJSON: parsed.nodeJSON)
        try FileManager.default.createDirectory(at: userStyleDirectory, withIntermediateDirectories: true)
        try Data(xml.utf8).write(to: userStyleDirectory.appendingPathComponent(id + ".csl"), options: .atomic)
        imported[id] = style
        _ = try call("clearEngines", [])
        return style.info
    }

    // MARK: Rendering

    /// Renders citations in document order plus the bibliography.
    /// - Parameters:
    ///   - itemsJSON: CSL-JSON array of every cited library record.
    ///   - clustersJSON: `[{ citationID, sourceIDs, locator, noteIndex }]` in document order.
    /// - Returns: JSON `{ style, citations: [{ citationID, html, text }], bibliography }`.
    func render(styleID: String, itemsJSON: String, clustersJSON: String) throws -> Data {
        try prepare()
        let info = try styleInfo(styleID)
        let (nodeJSON, locale) = try independentStyle(info.id)
        let infoJSON = String(decoding: try JSONEncoder().encode(info), as: UTF8.self)
        let result = try call("renderDocument", [info.id, nodeJSON, infoJSON, locale, itemsJSON, clustersJSON])
        return Data(result.utf8)
    }

    /// Prepares a style so the first citation in a document renders without a pause.
    /// Large styles take a second or two to build in JavaScriptCore.
    func warm(styleID: String) throws {
        try prepare()
        let info = try styleInfo(styleID)
        let (nodeJSON, locale) = try independentStyle(info.id)
        _ = try call("warmEngine", [info.id, nodeJSON, locale])
    }

    // MARK: Loading

    private func prepare() throws {
        guard context == nil else { return }
        guard let javaScript = JSContext() else { throw CitationEngineError.script("JavaScriptCore is unavailable.") }
        for script in [
            "var module = { exports: {} }; var exports = module.exports;",
            try text("citeproc", "js"),
            "var CSL = module.exports;",
            try text("cite-engine", "js")
        ] {
            javaScript.evaluateScript(script)
            if let exception = javaScript.exception {
                throw CitationEngineError.script("The citation engine failed to load: \(exception.toString() ?? "")")
            }
        }
        context = javaScript
        _ = try call("setLocales", [try text("CSLLocales", "json")])

        index = try JSONDecoder().decode([IndexEntry].self, from: try data("CSLStyleIndex", "json"))
        indexByID = Dictionary(index.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        styleData = try data("CSLStyles", "bin")
        loadImportedStyles()
    }

    private func loadImportedStyles() {
        let files = (try? FileManager.default.contentsOfDirectory(at: userStyleDirectory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "csl" {
            guard let xml = try? String(contentsOf: file, encoding: .utf8),
                  let parsed = try? parse(xml) else { continue }
            let id = file.deletingPathExtension().lastPathComponent
            if let style = try? makeImported(id: id, parsed: parsed.style, nodeJSON: parsed.nodeJSON) {
                imported[id] = style
            }
        }
    }

    private func parse(_ xml: String) throws -> (style: ParsedStyle, nodeJSON: String) {
        let result = try call("parseStyle", [xml])
        let style = try JSONDecoder().decode(ParsedStyle.self, from: Data(result.utf8))
        // Keep the node as JSON text; only JavaScript needs its structure.
        guard let object = try JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any],
              let node = object["node"] else { throw CitationEngineError.script("The style could not be read.") }
        let nodeJSON = String(decoding: try JSONSerialization.data(withJSONObject: node), as: UTF8.self)
        return (style, nodeJSON)
    }

    private func makeImported(id: String, parsed: ParsedStyle, nodeJSON: String) throws -> ImportedStyle {
        var mode = parsed.mode ?? "inline"
        if let parentID = parsed.parentID {
            guard let parent = indexByID[parentID] else { throw CitationEngineError.missingParent(parentID) }
            mode = parent.mode
        }
        let title = parsed.title.isEmpty ? "Imported CSL style" : parsed.title
        return ImportedStyle(
            info: StyleInfo(id: id, title: title, mode: mode, imported: true, popular: false),
            nodeJSON: nodeJSON,
            parentID: parsed.parentID,
            locale: parsed.locale
        )
    }

    /// The CSL node to render with and its locale. Dependent styles render with their parent.
    private func independentStyle(_ id: String) throws -> (String, String) {
        if let style = imported[id] {
            if let parentID = style.parentID {
                let (node, parentLocale) = try independentStyle(parentID)
                return (node, style.locale ?? parentLocale)
            }
            return (style.nodeJSON, style.locale ?? "en-US")
        }
        guard let entry = indexByID[id], let styleData,
              entry.offset >= 0, entry.offset + entry.length <= styleData.count else {
            throw CitationEngineError.unknownStyle(id)
        }
        let compressed = styleData.subdata(in: entry.offset..<(entry.offset + entry.length))
        let inflated = try (compressed as NSData).decompressed(using: .zlib) as Data
        return (String(decoding: inflated, as: UTF8.self), entry.locale)
    }

    private func call(_ function: String, _ arguments: [String]) throws -> String {
        guard let context, let engine = context.objectForKeyedSubscript("BrantlyCite") else {
            throw CitationEngineError.script("The citation engine is not loaded.")
        }
        context.exception = nil
        let value = engine.invokeMethod(function, withArguments: arguments)
        if let exception = context.exception {
            context.exception = nil
            throw CitationEngineError.script(Self.cleanMessage(exception.toString() ?? "The citation engine failed."))
        }
        return value?.toString() ?? ""
    }

    private func url(_ name: String, _ ext: String) throws -> URL {
        for directory in resources {
            let candidate = directory.appendingPathComponent(name).appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        throw CitationEngineError.missingResource("\(name).\(ext)")
    }

    private func data(_ name: String, _ ext: String) throws -> Data {
        try Data(contentsOf: url(name, ext), options: .mappedIfSafe)
    }

    private func text(_ name: String, _ ext: String) throws -> String {
        try String(contentsOf: url(name, ext), encoding: .utf8)
    }

    private static func info(_ entry: IndexEntry) -> StyleInfo {
        StyleInfo(id: entry.id, title: entry.title, mode: entry.mode, imported: false, popular: entry.popular)
    }

    private static func slug(_ value: String) -> String {
        var text = value.lowercased()
        for prefix in ["https://", "http://"] where text.hasPrefix(prefix) { text.removeFirst(prefix.count) }
        let pieces = text.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        return pieces.joined(separator: "-")
    }

    /// JavaScript errors arrive as "Error: message"; show only the message.
    private static func cleanMessage(_ message: String) -> String {
        message.hasPrefix("Error: ") ? String(message.dropFirst(7)) : message
    }
}
