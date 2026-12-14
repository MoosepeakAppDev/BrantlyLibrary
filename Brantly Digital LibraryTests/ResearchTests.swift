import Foundation
import PDFKit
import Testing
@testable import Brantly_Digital_Library

private func sample(_ kind: ReferenceKind) -> Book {
    var book = Book(title: "Leading Change_2", author: "Doe, Jane; World Health Organization", format: .pdf,
                    filePath: "/tmp/x.pdf", fileSize: 1, addedDate: Date(), publisher: "Pub")
    book.publicationDateText = "2021-03"
    book.research.kind = kind
    book.research.doi = "10.1000/ab_c"
    book.research.url = "https://example.org/a_b"
    book.research.editors = "Roe, Richard"
    book.research.container = "Container"
    book.research.pages = "10–20"
    book.research.issn = "1234-5678"
    book.research.institution = "Virginia Tech"
    book.research.thesisType = "PhD dissertation"
    book.research.reportNumber = "RR-1"
    return book
}

@Suite("Names")
struct PersonNameTests {
    @Test func parsesPeopleAndOrganizations() {
        let names = PersonName.parse(" Doe , Jane ;; World Health Organization;")
        #expect(names.map(\.family) == ["Doe", "World Health Organization"])
        #expect(names.map(\.given) == ["Jane", ""])
        #expect(names[1].isOrganization)
        #expect(PersonName.format(names) == "Doe, Jane; World Health Organization")
    }
}

@Suite("RIS export")
struct RISTests {
    private func lines(_ kind: ReferenceKind) -> [String] {
        RISExporter.citation(for: sample(kind)).components(separatedBy: "\r\n")
    }

    @Test func articleUsesJournalFields() {
        let ris = lines(.article)
        #expect(ris.first == "TY  - JOUR")
        #expect(ris.contains("T2  - Container"))
        #expect(ris.contains("SN  - 1234-5678"))
        #expect(ris.contains("SP  - 10") && ris.contains("EP  - 20"))
        #expect(!ris.contains { $0.hasPrefix("A2") })
    }

    @Test func editorsAreSecondaryAuthorsForBooksAndChapters() {
        #expect(lines(.book).contains("A2  - Roe, Richard"))
        #expect(lines(.chapter).contains("A2  - Roe, Richard"))
    }

    @Test func thesisAndReportUseInstitution() {
        #expect(lines(.thesis).contains("PB  - Virginia Tech"))
        #expect(lines(.thesis).contains("M3  - PhD dissertation"))
        #expect(lines(.report).contains("SN  - RR-1"))
    }

    @Test func lineBreaksCannotStartNewRecords() {
        var book = sample(.book)
        book.title = "Title\nER  - "
        #expect(RISExporter.citation(for: book).components(separatedBy: "ER  - ").count == 2)
    }
}

@Suite("BibTeX export")
struct BibTeXTests {
    @Test func requiredFieldsPerType() {
        #expect(ResearchUtilities.bibTeX(sample(.thesis)).contains("school = {Virginia Tech}"))
        #expect(ResearchUtilities.bibTeX(sample(.report)).contains("institution = {Virginia Tech}"))
        #expect(ResearchUtilities.bibTeX(sample(.report)).contains("number = {RR-1}"))
        #expect(ResearchUtilities.bibTeX(sample(.article)).contains("journal = {Container}"))
        #expect(ResearchUtilities.bibTeX(sample(.chapter)).contains("booktitle = {Container}"))
    }

    @Test func escapingAndVerbatimFields() {
        let bib = ResearchUtilities.bibTeX(sample(.article))
        #expect(bib.contains("title = {Leading Change\\_2}"))
        #expect(bib.contains("author = {Doe, Jane and {World Health Organization}}"))
        #expect(bib.contains("doi = {10.1000/ab_c}"))
        #expect(bib.contains("pages = {10--20}"))
    }
}

@Suite("Smart rules")
struct SmartRuleTests {
    private func book(_ title: String, _ kind: ReferenceKind, opened: Bool = false,
                      projects: [String: ReadingStage] = [:]) -> Book {
        var book = Book(title: title, author: "A", format: .pdf, filePath: "/tmp/\(title).pdf", fileSize: 1, addedDate: Date())
        book.research.kind = kind
        book.research.projects = projects
        if opened { book.lastOpenDate = Date() }
        return book
    }

    @Test func unreadArticlesAboutATopic() {
        let rules = SmartRuleSet(rules: [SmartRule(field: .kind, value: ReferenceKind.article.rawValue),
                                         SmartRule(field: .unread), SmartRule(field: .text, value: "leadership")])
        let books = [book("Leadership in teams", .article), book("Leadership", .book),
                     book("Leadership read", .article, opened: true), book("Other", .article)]
        #expect(books.filter { rules.matches($0, collection: "", annotated: nil) }.map(\.title) == ["Leadership in teams"])
    }

    @Test func annotatedInCollection() {
        let target = book("Annotated", .book, projects: ["Chapter 3": .reading])
        let rules = SmartRuleSet(rules: [SmartRule(field: .collection, value: "Chapter 3"), SmartRule(field: .annotated)])
        #expect(rules.matches(target, collection: "", annotated: [target.id]))
        #expect(!rules.matches(target, collection: "", annotated: []))
        #expect(!rules.matches(target, collection: "", annotated: nil))
    }

    @Test func negationAndAny() {
        let rules = SmartRuleSet(rules: [SmartRule(field: .kind, value: ReferenceKind.article.rawValue, negated: true),
                                         SmartRule(field: .stage, value: ReadingStage.toRead.rawValue)], matchAll: false)
        #expect(rules.matches(book("Book", .book), collection: "", annotated: nil))
        #expect(rules.matches(book("Queued", .article, projects: ["P": .toRead]), collection: "", annotated: nil))
        #expect(!rules.matches(book("Article", .article), collection: "", annotated: nil))
    }

    @Test func savedCollectionsWithoutRulesDecode() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"x","query":"","project":"","filter":"Unread"}"#
        let saved = try JSONDecoder().decode(ResearchSmartCollection.self, from: Data(json.utf8))
        #expect(saved.rules == nil)
    }
}

@Suite("Duplicates")
struct DuplicateTests {
    @Test func groupsTransitivelyAndByIdenticalFile() {
        func book(_ title: String, author: String = "A", configure: (inout Book) -> Void = { _ in }) -> Book {
            var book = Book(title: title, author: author, format: .pdf, filePath: "/tmp/\(title)", fileSize: 1, addedDate: Date())
            configure(&book)
            return book
        }
        let a = book("Alpha") { $0.research.doi = "10.1/x" }
        let b = book("Alpha copy") { $0.research.doi = "10.1/X"; $0.isbn = "9780306406157" }
        let c = book("Gamma") { $0.isbn = "9780306406157" }
        let d = book("Scan001", author: "B")
        let e = book("Renamed scan", author: "C")
        let f = book("Unique", author: "D")
        let groups = ResearchUtilities.duplicateGroups([a, b, c, d, e, f], fileHashes: [d.id: "same", e.id: "same", f.id: "other"])
        #expect(groups.count == 2)
        #expect(groups.contains { Set($0.books.map(\.id)) == [a.id, b.id, c.id] && $0.reasons == ["Same DOI", "Same ISBN"] })
        #expect(groups.contains { Set($0.books.map(\.id)) == [d.id, e.id] && $0.reasons == ["Identical file"] })
    }
}

@Suite("Document search")
struct DocumentIndexTests {
    @Test func searchesCatalogMetadata() async throws {
        var book = Book(title: "The Rift", author: "Walter Jon Williams", format: .epub,
                        filePath: "/tmp/missing.epub", fileSize: 0, addedDate: Date())
        book.tags = ["Earthquakes"]

        let hits = try await ResearchDocumentIndex().scan(
            [book], query: "earthquakes", scope: .metadata, ocr: false
        )

        #expect(hits.count == 1)
        #expect(hits.first?.source == .metadata)
        #expect(hits.first?.bookID == book.id)
    }

    @Test @MainActor func searchesStoredEPUBAnnotations() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let book = Book(title: "Annotated", author: "Reader", format: .epub,
                        filePath: "/tmp/missing.epub", fileSize: 0, addedDate: Date())
        let annotation = ReaderAnnotation(bookID: book.id, chapterID: "chapter-1", chapterTitle: "Opening",
                                          quote: "A fault line shifted", note: "Important evidence")
        try ReaderAnnotationStore(libraryDirectory: root).save([annotation], bookID: book.id)

        let hits = try await ResearchDocumentIndex().scan(
            [book], query: "evidence", scope: .annotations, ocr: false, libraryDirectory: root
        )

        #expect(hits.count == 1)
        #expect(hits.first?.source == .annotation)
        #expect(hits.first?.pageLabel == "Opening")
    }

    @Test func multiLineHighlightsAreRejoinedAndNotesKept() throws {
        let document = PDFDocument()
        document.insert(PDFPage(), at: 0)
        let page = try #require(document.page(at: 0))
        for (index, line) in ["first line", "second line"].enumerated() {
            let annotation = PDFAnnotation(bounds: CGRect(x: 50, y: 700 - index * 14, width: 100, height: 12), forType: .highlight, withProperties: nil)
            annotation.color = .yellow
            annotation.contents = line
            if index == 1 { annotation.setValue("key point", forAnnotationKey: PDFAnnotationKey(rawValue: "BrantlyComment")) }
            page.addAnnotation(annotation)
        }
        let note = PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 20, height: 20), forType: .text, withProperties: nil)
        note.contents = "page note"
        page.addAnnotation(note)

        let groups = ResearchDocumentIndex.annotationGroups(on: page)
        #expect(groups.map(\.quote) == ["first line second line", ""])
        #expect(groups.map(\.comment) == ["Comment: key point", "Note: page note"])
    }

    @Test func everyMatchOnAPageIsReturned() {
        let text = "Leadership first. " + String(repeating: "filler ", count: 80) + "leadership again."
        #expect(ResearchDocumentIndex.snippets(in: text, matching: "LEADERSHIP").count == 2)
    }
}

@MainActor
@Suite("Reader resizing")
struct ReaderResizingTests {
    private func makeSessionWithDocument() -> PDFReaderSession {
        let session = PDFReaderSession()
        let doc = PDFDocument()
        doc.insert(PDFPage(), at: 0)
        session.view.document = doc
        session.view.autoScales = true
        session.updateScaleState()
        return session
    }

    @Test func zoomInAndZoomOutAdjustScaleAndDisableAutoScale() {
        let session = makeSessionWithDocument()
        let initialScale = session.currentScale
        #expect(session.isAutoScaled)

        session.zoomIn()
        #expect(!session.isAutoScaled)
        #expect(session.currentScale > initialScale)

        let zoomedScale = session.currentScale
        session.zoomOut()
        #expect(session.currentScale < zoomedScale)
    }

    @Test func zoomToPresetAndActualSize() {
        let session = makeSessionWithDocument()

        session.zoomTo(scale: 1.5)
        #expect(!session.isAutoScaled)
        #expect(abs(session.currentScale - 1.5) < 0.001)
        #expect(session.zoomDescription == "150%")

        session.zoomToActualSize()
        #expect(!session.isAutoScaled)
        #expect(abs(session.currentScale - 1.0) < 0.001)
        #expect(session.zoomDescription == "100%")

        session.zoomToFit()
        #expect(session.isAutoScaled)
        #expect(session.zoomDescription.hasPrefix("Fit ("))
    }

    @Test func displayModesCanBeChanged() {
        let session = makeSessionWithDocument()
        #expect(session.displayMode == .singlePageContinuous)

        session.setDisplayMode(.twoUp)
        #expect(session.displayMode == .twoUp)
        #expect(session.view.displayMode == .twoUp)

        session.setDisplayMode(.singlePage)
        #expect(session.displayMode == .singlePage)
        #expect(session.view.displayMode == .singlePage)
    }
}
