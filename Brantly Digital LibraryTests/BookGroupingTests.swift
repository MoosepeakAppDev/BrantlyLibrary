import Foundation
import Testing
@testable import Brantly_Digital_Library

@Suite("Combining formats of one book")
struct BookGroupingTests {
    private func file(_ stem: String, _ format: BookFormat, isbn: String? = nil, related: Set<String> = [],
                      title: String = "", author: String = "", quality: Int = 0) -> BookGrouping.Candidate {
        BookGrouping.Candidate(id: UUID(), isExisting: false, formats: [format], isbn: isbn, relatedISBNs: related,
                               title: title.isEmpty ? stem : title, author: author, fileStem: stem, quality: quality)
    }

    private func existing(_ title: String, author: String, formats: Set<BookFormat>, isbn: String? = nil) -> BookGrouping.Candidate {
        BookGrouping.Candidate(id: UUID(), isExisting: true, formats: formats, isbn: isbn, title: title, author: author)
    }

    @Test func sameFileNameInTwoFormatsBecomesOneRecordLedByThePDF() {
        let epub = file("Sandworm (z-lib.org)", .epub)
        let pdf = file("Sandworm", .pdf)
        let decisions = BookGrouping.decide([epub, pdf])
        #expect(decisions[pdf.id] == .primary)
        #expect(decisions[epub.id] == .attach(to: pdf.id))
    }

    @Test func printAndEbookEditionsMatchThroughTheirWork() {
        let print = file("decision_to_attack", .pdf, isbn: "9780820349206", related: ["9780820349206", "9780820349213"], quality: 3)
        let ebook = file("Brantly - Decision to Attack", .epub, isbn: "9780820349213")
        let decisions = BookGrouping.decide([print, ebook])
        #expect(decisions[print.id] == .primary)
        #expect(decisions[ebook.id] == .attach(to: print.id))
    }

    @Test func isbn10AndIsbn13OfOneEditionMatch() {
        #expect(BookGrouping.isbn13("0198501234") == "9780198501237")
        let a = file("one", .pdf, isbn: "0198501234")
        let b = file("two", .epub, isbn: "9780198501237")
        #expect(BookGrouping.decide([a, b])[b.id] == .attach(to: a.id))
    }

    @Test func newFormatsJoinBooksAlreadyInTheLibrary() {
        let library = existing("The Hacker and the State", author: "Buchanan, Ben", formats: [.pdf])
        let epub = file("hacker_state", .epub, title: "The Hacker and the State: Cyber Attacks", author: "Ben Buchanan")
        let secondPDF = file("Hacker and State", .pdf, title: "The Hacker and the State", author: "Buchanan, Ben")
        let decisions = BookGrouping.decide([library, epub, secondPDF])
        #expect(decisions[epub.id] == .attach(to: library.id))
        #expect(decisions[secondPDF.id] == .duplicate(of: library.id))
        #expect(decisions[library.id] == nil)
    }

    @Test func aSecondCopyInTheSameFormatIsADuplicate() {
        let first = file("Cyber War", .pdf, quality: 2)
        let copy = file("Cyber War", .pdf)
        let decisions = BookGrouping.decide([first, copy])
        #expect(decisions[first.id] == .primary)
        #expect(decisions[copy.id] == .duplicate(of: first.id))
    }

    @Test func differentBooksStaySeparate() {
        let a = file("Sandworm", .pdf, title: "Sandworm", author: "Greenberg, Andy")
        let b = file("The Cuckoo's Egg", .epub, title: "The Cuckoo's Egg", author: "Stoll, Clifford")
        let decisions = BookGrouping.decide([a, b])
        #expect(decisions[a.id] == .standalone)
        #expect(decisions[b.id] == .standalone)
    }

    @Test func unknownAuthorsAndShortTitlesDoNotMatch() {
        #expect(BookGrouping.titleKey(title: "Collected Essays", author: "Unknown author") == nil)
        #expect(BookGrouping.titleKey(title: "Notes", author: "Smith, Jane") == nil)
        #expect(BookGrouping.stemKey("ch1") == nil)
    }
}

@Suite("Importing several formats")
@MainActor
struct MultiFormatImportTests {
    @Test func attachesFormatsToNewAndExistingRecordsInOneSave() throws {
        let test = try TestLibrary()
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("BrantlyFormats-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        func write(_ name: String) throws -> URL {
            let url = source.appendingPathComponent(name)
            try Data(name.utf8).write(to: url)
            return url
        }

        var existing = ReferenceImporter.emptyRecord()
        existing.title = "Already Here"
        try test.manager.addBook(existing)

        let pdf = try write("Sandworm.pdf")
        let epub = try write("Sandworm.epub")
        let mobi = try write("Already Here.mobi")
        let record = Book(title: "Sandworm", author: "Greenberg, Andy", format: .pdf, filePath: pdf.path, fileSize: 10, addedDate: Date())

        try test.manager.addBooks([record], attaching: [record.id: [epub], existing.id: [mobi]])

        let reopened = test.reopened()
        let sandworm = try #require(reopened.books.first { $0.id == record.id })
        #expect(sandworm.alternateDocuments.map(\.format) == [.epub])
        let alreadyHere = try #require(reopened.books.first { $0.id == existing.id })
        #expect(alreadyHere.alternateDocuments.map(\.format) == [.mobi])
        // Each version is copied into the library; the originals stay where they were.
        for version in sandworm.alternateDocuments + alreadyHere.alternateDocuments {
            #expect(FileManager.default.fileExists(atPath: test.directory.appendingPathComponent(version.filename).path))
        }
        #expect(FileManager.default.fileExists(atPath: epub.path))
    }
}
