import Foundation
import Testing
@testable import Brantly_Digital_Library

@Suite("CSL citation engine")
struct CitationEngineTests {
    private let book = """
    {"id":"8F3C1D2E-0000-4000-8000-000000000001","type":"book","title":"The Shape of Networks",\
    "author":[{"family":"Rivera","given":"Ana"}],"publisher":"Harbor Press","issued":{"date-parts":[[2021]]}}
    """
    private let article = """
    {"id":"8F3C1D2E-0000-4000-8000-000000000002","type":"article-journal","title":"Cyber Deterrence Revisited",\
    "author":[{"family":"Okafor","given":"Chidi"}],"container-title":"Journal of Strategic Studies",\
    "volume":"44","issue":"2","page":"101-130","issued":{"date-parts":[[2020,3]]}}
    """
    private let bookID = "8F3C1D2E-0000-4000-8000-000000000001"
    private let articleID = "8F3C1D2E-0000-4000-8000-000000000002"

    private struct Rendered: Decodable {
        struct Citation: Decodable { var citationID: String; var text: String }
        struct Bibliography: Decodable { var text: String; var html: String; var entries: [String] }
        var style: CitationEngine.StyleInfo
        var citations: [Citation]
        var bibliography: Bibliography
    }

    /// Shared so large styles are built once; engines are reset before every render.
    private static let sharedEngine = CitationEngine(
        userStyleDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("BrantlyCSL-shared-" + UUID().uuidString)
    )

    private func makeEngine(isolated: Bool = false) -> CitationEngine {
        guard isolated else { return Self.sharedEngine }
        let styles = FileManager.default.temporaryDirectory.appendingPathComponent("BrantlyCSL-" + UUID().uuidString)
        return CitationEngine(userStyleDirectory: styles)
    }

    private func render(_ engine: CitationEngine, style: String, items: [String], clusters: String) async throws -> Rendered {
        let data = try await engine.render(styleID: style, itemsJSON: "[\(items.joined(separator: ","))]", clustersJSON: clusters)
        return try JSONDecoder().decode(Rendered.self, from: data)
    }

    @Test func classifiesNoteNumericAndInlineStyles() async throws {
        let engine = makeEngine()
        #expect(try await engine.styleInfo("chicago-notes-bibliography").mode == "note")
        #expect(try await engine.styleInfo("ieee").mode == "numeric")
        #expect(try await engine.styleInfo("apa").mode == "inline")
    }

    @Test func listsPopularStylesFirst() async throws {
        let styles = try await makeEngine().styles()
        #expect(styles.first?.id == "apa")
        #expect(styles.count > 2000)
    }

    @Test func rejectsUnknownStylesAndMapsLegacyNames() async throws {
        let engine = makeEngine()
        await #expect(throws: CitationEngineError.self) { try await engine.styleInfo("vancouver") }
        #expect(try await engine.styleInfo("APA 7").id == "apa")
    }

    @Test func chicagoNotesAreFullThenShortened() async throws {
        let result = try await render(makeEngine(), style: "chicago-notes-bibliography", items: [book, article], clusters: """
        [{"citationID":"a","sourceIDs":["\(bookID)"],"locator":"12","noteIndex":1},
         {"citationID":"b","sourceIDs":["\(articleID)"],"noteIndex":2},
         {"citationID":"c","sourceIDs":["\(bookID)"],"locator":"40","noteIndex":3}]
        """)
        #expect(result.style.mode == "note")
        #expect(result.citations[0].text == "Ana Rivera, The Shape of Networks (Harbor Press, 2021), 12.")
        #expect(result.citations[2].text == "Rivera, The Shape of Networks, 40.")
        #expect(result.bibliography.entries.count == 2)
        #expect(result.bibliography.html.contains("<i>The Shape of Networks</i>"))
    }

    @Test func numericStylesNumberInCitationOrder() async throws {
        let result = try await render(makeEngine(), style: "ieee", items: [book, article], clusters: """
        [{"citationID":"a","sourceIDs":["\(articleID)"],"noteIndex":0},
         {"citationID":"b","sourceIDs":["\(bookID)"],"noteIndex":0}]
        """)
        #expect(result.citations.map { $0.text } == ["[1]", "[2]"])
        #expect(result.bibliography.text.hasPrefix("[1] C. Okafor"))
    }

    @Test func importsDependentStylesThroughTheirParent() async throws {
        let engine = makeEngine(isolated: true)
        let info = try await engine.importStyle(xml: """
        <?xml version="1.0" encoding="utf-8"?>
        <style xmlns="http://purl.org/net/xbiblio/csl" class="in-text" version="1.0">
          <info>
            <title>Example Journal of Security</title>
            <id>http://www.zotero.org/styles/example-journal-of-security</id>
            <link href="http://www.zotero.org/styles/apa" rel="independent-parent"/>
          </info>
        </style>
        """)
        #expect(info.imported)
        #expect(info.mode == "inline")
        #expect(try await engine.styles().contains(info))
        let result = try await render(engine, style: info.id, items: [book], clusters: """
        [{"citationID":"a","sourceIDs":["\(bookID)"],"noteIndex":0}]
        """)
        #expect(result.citations[0].text == "(Rivera, 2021)")
    }

    @Test func rejectsFilesThatAreNotCSL() async throws {
        await #expect(throws: CitationEngineError.self) { try await makeEngine().importStyle(xml: "<html></html>") }
    }

    @Test func reusedEnginesStartEachDocumentFresh() async throws {
        let engine = makeEngine()
        let first = try await render(engine, style: "ieee", items: [book, article], clusters: """
        [{"citationID":"a","sourceIDs":["\(articleID)"],"noteIndex":0},{"citationID":"b","sourceIDs":["\(bookID)"],"noteIndex":0}]
        """)
        let second = try await render(engine, style: "ieee", items: [book, article], clusters: """
        [{"citationID":"a","sourceIDs":["\(bookID)"],"noteIndex":0},{"citationID":"b","sourceIDs":["\(articleID)"],"noteIndex":0}]
        """)
        #expect(first.bibliography.text.hasPrefix("[1] C. Okafor"))
        #expect(second.bibliography.text.hasPrefix("[1] A. Rivera"))
        let edited = book.replacingOccurrences(of: "The Shape of Networks", with: "Networks Revised")
        let third = try await render(engine, style: "ieee", items: [edited], clusters: """
        [{"citationID":"a","sourceIDs":["\(bookID)"],"noteIndex":0}]
        """)
        #expect(third.bibliography.text.contains("Networks Revised"))
        #expect(third.bibliography.entries.count == 1)
    }

    @Test func missingSourcesReportAnError() async throws {
        await #expect(throws: CitationEngineError.self) {
            try await render(makeEngine(), style: "apa", items: [book], clusters: """
            [{"citationID":"a","sourceIDs":["00000000-0000-0000-0000-000000000000"],"noteIndex":0}]
            """)
        }
    }
}
