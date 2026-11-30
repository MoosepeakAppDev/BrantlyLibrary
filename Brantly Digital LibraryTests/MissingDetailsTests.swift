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
