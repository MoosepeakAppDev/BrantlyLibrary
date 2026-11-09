import Foundation
import Testing
@testable import Brantly_Digital_Library

@MainActor
@Suite("Reference-only records")
struct ReferenceRecordTests {
    private func reference(_ title: String, doi: String = "") -> Book {
        var book = Book(title: title, author: "Doe, Jane", format: .pdf, filePath: "", fileSize: 0, addedDate: Date())
        book.research.kind = .article
        book.research.doi = doi
        return book
    }

    @Test func recordsWithoutFilesSaveAndReload() throws {
        let library = try TestLibrary()
        try library.manager.addBooks([reference("No file"), reference("Also none")])
        let reopened = library.reopened()
        #expect(reopened.errorMessage == nil)
        #expect(reopened.books.count == 2)
        #expect(reopened.books.allSatisfy { !$0.hasFile && $0.kindLabel == "No file" })
    }

    @Test func ratingsAndFlagsPersistForArticles() throws {
        let library = try TestLibrary()
        var article = reference("Rated article")
        article.rating = 5
        article.flag = .red
        try library.manager.addBooks([article])

        let reopened = try #require(library.reopened().books.first)
        #expect(reopened.rating == 5)
        #expect(reopened.flag == .red)
    }

    @Test func copyingALibraryKeepsReferenceOnlyRecords() throws {
        let library = try TestLibrary()
        try library.manager.addBooks([reference("Reference")])
        try library.add("With file")
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("Copy-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try library.manager.copyLibrary(to: destination)
        let copy = LibraryManager(directory: destination)
        #expect(copy.books.count == 2)
        #expect(copy.books.filter(\.hasFile).count == 1)
    }

    @Test func attachingAFileToAReference() throws {
        let library = try TestLibrary()
        let record = reference("Needs PDF")
        try library.manager.addBooks([record])
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        try Data("pdf bytes".utf8).write(to: source)
        try library.manager.attachFile(source, to: record.id)
        let attached = try #require(library.reopened().books.first)
        #expect(attached.hasFile && attached.format == .pdf && attached.fileSize == 9)
        #expect(FileManager.default.fileExists(atPath: attached.filePath))
        // A second file becomes another version instead of replacing the first.
        try library.manager.attachFile(source, to: record.id)
        #expect(library.manager.books.first?.alternateDocuments.count == 1)
    }

    @Test func mergingAReferenceAdoptsTheDuplicatesFile() throws {
        let library = try TestLibrary()
        let record = reference("Article", doi: "10.1000/abc")
        try library.manager.addBooks([record])
        let withFile = try library.add("Article scan") { $0.research.doi = "10.1000/ABC" }
        library.manager.mergeBooks([record.id, withFile.id], keeping: record.id)
        #expect(library.manager.errorMessage == nil)
        let merged = try #require(library.manager.books.first)
        #expect(library.manager.books.count == 1)
        #expect(merged.id == record.id && merged.hasFile && merged.alternateDocuments.isEmpty)
    }
}
