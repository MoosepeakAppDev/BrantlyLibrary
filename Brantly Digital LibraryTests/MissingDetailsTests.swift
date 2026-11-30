import Foundation
import PDFKit
import Testing
@testable import Brantly_Digital_Library

@Suite("Missing titles and authors")
struct MissingDetailsTests {
    private func book(_ title: String, author: String = "Doe, Jane") -> Book {
        Book(title: title, author: author, format: .pdf, filePath: "", fileSize: 0, addedDate: Date(timeIntervalSince1970: 0))
    }

    @Test func recognizesPlaceholderTitles() {
        for title in ["", "  ", "9780199202690", "0521851289.Cambridge.University.Press.The.Cambridge.Companion",
                      "409", "report_final_v2", "Notes.docx", "Untitled", "Scan", "Microsoft Word - draft.doc", "eCopy, Inc"] {
            #expect(MetadataRetrieval.isPlaceholderTitle(title), "\(title)")
        }
        for title in ["The Oxford Companion to Philosophy", "1984", "Sula", "Torture and the ticking bomb", "J.R.R. Tolkien: A Biography"] {
            #expect(!MetadataRetrieval.isPlaceholderTitle(title), "\(title)")
        }
    }

    @Test func recognizesUnknownAuthors() {
        for author in ["", "Unknown", "unknown author", " Anonymous "] { #expect(MetadataRetrieval.isUnknownAuthor(author)) }
        #expect(!MetadataRetrieval.isUnknownAuthor("Brecher, Bob"))
        #expect(MetadataRetrieval.needsTitleOrAuthor(book("Real Title", author: "Unknown")))
        #expect(MetadataRetrieval.needsTitleOrAuthor(book("9780199202690")))
        #expect(!MetadataRetrieval.needsTitleOrAuthor(book("Real Title")))
    }

    @Test func findsAnISBNUsedAsATitle() {
        #expect(MetadataRetrieval.isbn(inTitle: "0521851289.Cambridge.University.Press.The.Cambridge.Companion") == "0521851289")
        #expect(MetadataRetrieval.isbn(inTitle: "9780199202690") == "9780199202690")
        // A wrong check digit, or digits inside a longer number, are not ISBNs.
        #expect(MetadataRetrieval.isbn(inTitle: "0521851288.Cambridge") == nil)
        #expect(MetadataRetrieval.isbn(inTitle: "Report 197802199202690") == nil)
        #expect(MetadataRetrieval.isbn(inTitle: "The Oxford Companion to Philosophy") == nil)
    }

    @Test func fillReplacesOnlyPlaceholders() {
        var online = book("Climate, Affluence, and Culture", author: "Van de Vliert, Evert")
        online.isbn = "0521517877"
        let filled = MetadataRetrieval.fill(book("0521517877.Cambridge.University.Press.Climate", author: "Unknown"), from: online)
        #expect(filled.title == "Climate, Affluence, and Culture")
        #expect(filled.author == "Van de Vliert, Evert")

        let kept = MetadataRetrieval.fill(book("My Own Title", author: "Smith, Ann"), from: online)
        #expect(kept.title == "My Own Title" && kept.author == "Smith, Ann")

        // A placeholder from the other side never replaces anything.
        let unchanged = MetadataRetrieval.fill(book("Scan", author: "Unknown"), from: book("Document1", author: "Unknown author"))
        #expect(unchanged.title == "Scan" && unchanged.author == "Unknown")
    }

    @Test func readsTitleAndAuthorFromTheFileWithoutGoingOnline() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let document = PDFDocument()
        document.insert(PDFPage(), at: 0)
        document.documentAttributes = [
            PDFDocumentAttribute.titleAttribute: "Understanding Securitisation Theory",
            PDFDocumentAttribute.authorAttribute: "Thierry Balzacq"
        ]
        #expect(document.write(to: url))

        var record = book("Scan", author: "Unknown")
        record.filePath = url.path
        let found = try await MetadataRetrieval.findTitleAndAuthor(for: record)
        #expect(found.title == "Understanding Securitisation Theory")
        #expect(!MetadataRetrieval.isUnknownAuthor(found.author))
        #expect(!MetadataRetrieval.needsTitleOrAuthor(found))
    }

    @Test func recordsWithRealDetailsAreLeftAlone() async throws {
        let record = book("The Oxford Companion to Philosophy", author: "Honderich, Ted")
        #expect(try await MetadataRetrieval.findTitleAndAuthor(for: record) == record)
    }

    @Test func shelfFilterShowsOnlyRecordsMissingDetails() {
        let books = [book("Real Title"), book("Real Title 2", author: "Unknown"), book("9780199202690")]
        let shown = BookFilter(missingDetailsOnly: true).apply(to: books, modified: [:], search: nil)
        #expect(Set(shown.map(\.title)) == ["Real Title 2", "9780199202690"])
        #expect(LibrarySidebarSummary(books).missingDetailsCount == 2)
    }
}

@Suite("Checking titles and authors against the document")
struct DocumentEvidenceTests {
    private static let pageText = """
    Geographies of folded life: How immunity reframes biosecurity
    Steve Hinchliffe and Nick J. Ward
    Abstract. This paper considers biosecurity and the immune system.
    """

    @Test func confirmsOnlyWhatTheDocumentShows() {
        let evidence = DocumentEvidence(text: Self.pageText, heading: nil, byline: nil)
        #expect(evidence.confirms(title: "Geographies of Folded Life"))
        #expect(evidence.confirms(title: "6.1. Wk 5 Geographies of folded life- How immunity reframes biosecurity"))
        #expect(!evidence.confirms(title: "07 qxp"))
        #expect(!evidence.confirms(title: "7+maket NV 27 1"))
        #expect(!evidence.confirms(title: "14 Chyba pp122-136FIX"))
        #expect(evidence.confirms(author: "Hinchliffe, Steve; Ward, Nick J."))
        #expect(!evidence.confirms(author: "Brantly, Nataliya"))
        #expect(!evidence.confirms(author: "MC AKAY"))
    }

    @Test func readsBylinesAsNames() {
        #expect(BookMetadataService.names(inByline: "Steve Hinchliffe and Nick J. Ward") == "Hinchliffe, Steve; Ward, Nick J.")
        #expect(BookMetadataService.names(inByline: "Anna Smith¹, Ben Jones²") == "Smith, Anna; Jones, Ben")
        #expect(BookMetadataService.names(inByline: "Department of Geography, University of Exeter") == nil)
        #expect(BookMetadataService.names(inByline: "Volume 12, Issue 3") == nil)
        #expect(BookMetadataService.names(inByline: "Abstract") == nil)
    }

    @Test func recognizesWorkingFileTitlesAndAccountAuthors() {
        for title in ["07 qxp", "6/7/8/2014", "7: 1998", "12.15.24", "14 Chyba pp122-136FIX", "08 29 Feldstein Global AI FORMATTED v2.docx"] {
            #expect(MetadataRetrieval.isPlaceholderTitle(title), "\(title)")
        }
        for author in ["GMC1", "a", "23", "wadwap", "Microsoft Word"] {
            #expect(MetadataRetrieval.isUnknownAuthor(author), "\(author)")
        }
        for author in ["Plato", "UNESCO", "Welch, Suzy", "Post, Washington"] {
            #expect(!MetadataRetrieval.isUnknownAuthor(author), "\(author)")
        }
        // "FINAL" only casts doubt; a document that shows the title settles it.
        let evidence = DocumentEvidence(text: "THE FINAL DAYS OF THE EMPIRE by Jane Doe", heading: nil, byline: nil)
        #expect(MetadataRetrieval.isPlaceholderTitle("THE FINAL DAYS OF THE EMPIRE"))
        #expect(MetadataRetrieval.isTitleConfirmed("THE FINAL DAYS OF THE EMPIRE", by: evidence))
        #expect(!MetadataRetrieval.isTitleConfirmed("07 qxp", by: evidence))
    }

    /// Writes a one-page PDF with a large title, a byline, and body text, plus misleading
    /// details stored in the file, like a typeset article saved from a layout program.
    private static func makeArticle(title: String, byline: String, at url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, [
            kCGPDFContextTitle: "07 qxp", kCGPDFContextAuthor: "MC AKAY"
        ] as CFDictionary))
        context.beginPDFPage(nil)
        func draw(_ text: String, size: CGFloat, y: CGFloat) {
            let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font]))
            context.textPosition = CGPoint(x: 50, y: y)
            CTLineDraw(line, context)
        }
        draw(title, size: 22, y: 700)
        draw(byline, size: 12, y: 670)
        draw("Abstract. This study examines how archives record the movement of migratory birds.", size: 10, y: 630)
        draw("Records from coastal observatories are compared across several decades of fieldwork.", size: 10, y: 615)
        context.endPDFPage()
        context.closePDF()
    }

    @Test func replacesStoredDetailsTheDocumentContradicts() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        // A title no catalog holds, so the first page itself is the source.
        let title = "Zephyrine Ledgers of Quillmouth Observatory Birds"
        try Self.makeArticle(title: title, byline: "Orla Penhallow and Tamsin Vreeland", at: url)

        var record = Book(title: "07 qxp", author: "MC AKAY", format: .pdf, filePath: url.path, fileSize: 0, addedDate: Date(timeIntervalSince1970: 0))
        record.research.kind = .article
        let found = try await MetadataRetrieval.findTitleAndAuthor(for: record)
        #expect(found.title == title)
        #expect(found.author == "Penhallow, Orla; Vreeland, Tamsin")
    }

    @Test func keepsDetailsTheDocumentConfirms() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let title = "Zephyrine Ledgers of Quillmouth Observatory Birds"
        try Self.makeArticle(title: title, byline: "Orla Penhallow and Tamsin Vreeland", at: url)
        let record = Book(title: title, author: "Penhallow, Orla; Vreeland, Tamsin", format: .pdf, filePath: url.path, fileSize: 0, addedDate: Date(timeIntervalSince1970: 0))
        #expect(try await MetadataRetrieval.findTitleAndAuthor(for: record) == record)
    }
}

@Suite("First-page headings and bylines")
struct HeadingAndBylineTests {
    @Test func rejectsJournalNamesAndSectionLabels() {
        #expect(!MetadataRetrieval.isPlausibleHeading("Journal of Homeland Security and Emergency Management"))
        #expect(!MetadataRetrieval.isPlausibleHeading("International Journal of Cyber Warfare"))
        #expect(!MetadataRetrieval.isPlausibleHeading("Abstract and Key Findings"))
        #expect(MetadataRetrieval.isPlausibleHeading("Oil and Geopolitics: The Oil Crises of the 1970s"))
    }

    @Test func rejectsLinesThatAreNotBylines() {
        #expect(BookMetadataService.names(inByline: "Medically Reviewed By Erica Patino") == nil)
        #expect(BookMetadataService.names(inByline: "National Cybersecurity Division") == nil)
        #expect(BookMetadataService.names(inByline: "By Jane Doe") == "Doe, Jane")
    }
}
