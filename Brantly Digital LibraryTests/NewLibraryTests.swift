import Foundation
import Testing
@testable import Brantly_Digital_Library

@Suite("Creating libraries")
@MainActor
struct NewLibraryTests {
    private func emptyFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("BrantlyNewLibrary-" + UUID().uuidString, isDirectory: true)
    }

    @Test func createsAnEmptyLibraryAndKeepsTheOldOne() throws {
        let test = try TestLibrary()
        var book = ReferenceImporter.emptyRecord()
        book.title = "Kept in the original library"
        try test.manager.addBook(book)

        let folder = emptyFolder()
        try test.manager.createLibrary(at: folder)

        #expect(test.manager.isAvailable)
        #expect(test.manager.books.isEmpty)
        #expect(test.manager.directory.standardizedFileURL == folder.standardizedFileURL)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("catalog.json").path))
        #expect(test.reopened().books.map(\.title) == ["Kept in the original library"])

        // The new library accepts records like any other.
        try test.manager.addBook(ReferenceImporter.emptyRecord())
        #expect(LibraryManager(directory: folder).books.count == 1)
    }

    @Test func refusesAFolderThatAlreadyHoldsALibrary() throws {
        let test = try TestLibrary()
        #expect(throws: LibraryStorageError.self) { try test.manager.createLibrary(at: test.directory) }
        #expect(test.manager.directory.standardizedFileURL == test.directory.standardizedFileURL)
    }

    @Test func createsAMissingFolder() throws {
        let test = try TestLibrary()
        let folder = emptyFolder().appendingPathComponent("Nested Library", isDirectory: true)
        try test.manager.createLibrary(at: folder)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("catalog.json").path))
    }
}
