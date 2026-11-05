import Foundation
import Testing
@testable import Brantly_Digital_Library

/// A throwaway library folder plus helpers to create source files.
@MainActor
struct TestLibrary {
    let directory: URL
    let manager: LibraryManager

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("BrantlyTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        manager = LibraryManager(directory: directory)
    }

    /// Opens the same folder again, as another launch or Mac would.
    func reopened() -> LibraryManager { LibraryManager(directory: directory) }

    @discardableResult
    func add(_ title: String, author: String = "Doe, Jane", contents: String? = nil,
             configure: (inout Book) -> Void = { _ in }) throws -> Book {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        try Data((contents ?? UUID().uuidString).utf8).write(to: source)
        var book = Book(title: title, author: author, format: .pdf, filePath: source.path, fileSize: 1, addedDate: Date())
        configure(&book)
        try manager.addBook(book)
        return try #require(manager.books.first { $0.id == book.id })
    }

    func catalogJSON() throws -> [String: Any] {
        let data = try Data(contentsOf: directory.appendingPathComponent("catalog.json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func historyCount() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("History").path).count) ?? 0
    }
}
