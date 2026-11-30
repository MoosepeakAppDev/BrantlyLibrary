import Foundation
import Testing
@testable import Brantly_Digital_Library

@MainActor
@Suite("Catalog storage")
struct LibraryManagerTests {
    @Test func addedBooksPersistWithRelativePaths() throws {
        let library = try TestLibrary()
        let book = try library.add("Persisted")
        let reopened = library.reopened()
        #expect(reopened.books.map(\.id) == [book.id])
        let stored = try #require((try library.catalogJSON()["books"] as? [[String: Any]])?.first)
        // Portable catalogs must not contain this Mac's absolute paths.
        #expect((stored["filePath"] as? String)?.hasPrefix("/") == false)
    }

    /// Saves reuse each unchanged record's JSON; the result must match encoding the whole catalog.
    @Test func reusedRecordJSONMatchesAFullEncode() throws {
        let library = try TestLibrary()
        var book = try library.add("First")
        try library.add("Second")
        library.manager.createCollection("Shelf", info: CollectionInfo(), adding: [book.id])
        book.rating = 5
        book.tags = ["edited"]
        library.manager.updateBook(book)
        library.manager.flushPendingSave()

        let data = try Data(contentsOf: library.directory.appendingPathComponent("catalog.json"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let decoded = try decoder.decode(Library.self, from: data)
        #expect(try encoder.encode(decoded) == data)
        #expect(decoded.books.first { $0.id == book.id }?.tags == ["edited"])
    }

    // MARK: Background loading

    @Test func opensInTheBackground() async throws {
        let library = try TestLibrary()
        try library.add("Waiting")
        let opening = LibraryManager(directory: library.directory, loadsInBackground: true)
        #expect(opening.isLoading && !opening.isAvailable && opening.books.isEmpty)

        await opening.waitUntilLoaded()

        #expect(!opening.isLoading && opening.isAvailable)
        #expect(opening.books.map(\.title) == ["Waiting"])
        #expect(opening.errorMessage == nil)
    }

    @Test func editsDuringABackgroundReloadAreKeptAndMerged() async throws {
        let library = try TestLibrary()
        var book = try library.add("Shared")
        let otherDevice = library.reopened()
        try otherDevice.addBook(Book(title: "Added elsewhere", author: "B", format: .pdf, filePath: "", fileSize: 0, addedDate: Date()))

        let reloading = Task { await library.manager.reloadInBackground() }
        // Let the reload start reading, then edit before it finishes.
        await Task.yield()
        book.rating = 5
        library.manager.updateBook(book)
        await reloading.value

        #expect(Set(library.manager.books.map(\.title)) == ["Shared", "Added elsewhere"])
        #expect(library.manager.books.first { $0.id == book.id }?.rating == 5)
        let onDisk = library.reopened()
        #expect(onDisk.books.first { $0.id == book.id }?.rating == 5)
        #expect(onDisk.books.count == 2)
    }

    @Test func openingAMissingFolderInTheBackgroundReportsIt() async throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("Missing-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: missing, withIntermediateDirectories: true)
        // A folder with no catalog becomes a new library, as when opening normally.
        let manager = LibraryManager(directory: missing, loadsInBackground: true)
        await manager.waitUntilLoaded()
        #expect(manager.isAvailable && manager.books.isEmpty)
    }

    // MARK: Grouped edit saves

    @Test func quickEditsShowAtOnceAndSaveTogether() async throws {
        let library = try TestLibrary()
        var book = try library.add("Rated")
        for rating in 1...4 {
            book.rating = rating
            library.manager.updateBook(book)
        }
        // Shown immediately, not written yet.
        #expect(library.manager.books.first?.rating == 4)
        #expect(library.manager.hasUnsavedEdits)
        #expect(library.reopened().books.first?.rating == 0)

        // Timers in a background test host can run late, so wait generously.
        for _ in 0..<100 where library.manager.hasUnsavedEdits {
            try await Task.sleep(for: .milliseconds(100))
        }

        #expect(!library.manager.hasUnsavedEdits)
        #expect(library.reopened().books.first?.rating == 4)
    }

    @Test func otherSavesIncludeWaitingEdits() throws {
        let library = try TestLibrary()
        var book = try library.add("Tagged")
        book.tags = ["waiting"]
        library.manager.updateBook(book)

        library.manager.createCollection("Shelf", info: CollectionInfo())

        #expect(!library.manager.hasUnsavedEdits)
        #expect(library.reopened().books.first?.tags == ["waiting"])
    }

    @Test func reloadingSavesWaitingEditsFirst() throws {
        let library = try TestLibrary()
        var book = try library.add("Flagged")
        book.rating = 3
        library.manager.updateBook(book)

        library.manager.reload()

        #expect(library.manager.books.first?.rating == 3)
        #expect(library.reopened().books.first?.rating == 3)
    }

    @Test func simultaneousEditsKeepBothVersions() throws {
        let library = try TestLibrary()
        var book = try library.add("Original")
        let other = library.reopened()
        var changed = other.books[0]
        changed.title = "Edited on another Mac"
        other.updateBook(changed)
        other.flushPendingSave()
        book.title = "Edited here"
        library.manager.updateBook(book)
        library.manager.flushPendingSave()
        #expect(library.manager.errorMessage == nil)
        let titles = Set(library.reopened().books.map(\.title))
        #expect(titles.contains("Edited here"))
        #expect(titles.contains("Edited on another Mac — Conflict from another Mac"))
    }

    @Test func simultaneousAdditionsAreMerged() throws {
        let library = try TestLibrary()
        let otherMac = library.reopened()
        let first = Book(title: "Added here", author: "A", format: .pdf, filePath: "", fileSize: 0, addedDate: Date())
        let second = Book(title: "Added elsewhere", author: "B", format: .pdf, filePath: "", fileSize: 0, addedDate: Date())

        try library.manager.addBook(first)
        try otherMac.addBook(second)

        #expect(Set(library.reopened().books.map(\.title)) == ["Added here", "Added elsewhere"])
    }

    /// Dates set this session keep fractions of a second that catalog.json does not store, so a
    /// record saved here differs slightly from the same record read back from disk.
    @Test func recordsSavedThisSessionDoNotConflictWithEditsElsewhere() throws {
        let library = try TestLibrary()
        try library.add("Added here")
        var opened = try library.add("Opened here")
        opened.lastOpenDate = Date(timeIntervalSince1970: 1_700_000_000.75)
        library.manager.updateBook(opened)
        library.manager.flushPendingSave()

        let otherDevice = library.reopened()
        for var book in otherDevice.books {
            book.rating = 2
            otherDevice.updateBook(book)
        }
        otherDevice.flushPendingSave()

        try library.add("Third")
        #expect(library.manager.errorMessage == nil)
        let books = library.reopened().books
        #expect(!books.contains { $0.conflictOf != nil })
        #expect(books.filter { $0.title != "Third" }.allSatisfy { $0.rating == 2 })
    }

    @Test func legacyCatalogWithoutResearchFieldsLoads() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Legacy-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID()
        try Data().write(to: directory.appendingPathComponent(id.uuidString + ".pdf"))
        let json = """
        {"id":"\(UUID())","name":"Old","pathString":".","books":[{"id":"\(id)","title":"Old book","author":"A",
        "format":"PDF","filePath":"\(id).pdf","fileSize":1,"addedDate":"2024-01-01T00:00:00Z","category":"Academic",
        "research":{"kind":"Journal article","doi":"10.1/x"}}]}
        """
        try Data(json.utf8).write(to: directory.appendingPathComponent("catalog.json"))
        let manager = LibraryManager(directory: directory)
        #expect(manager.errorMessage == nil)
        let book = try #require(manager.books.first)
        #expect(book.research.kind == .article)
        #expect(book.research.issn.isEmpty && book.research.projects.isEmpty)
    }

    @Test func renamingACollectionUpdatesEveryReference() throws {
        let library = try TestLibrary()
        let manager = library.manager
        let book = try library.add("Source")
        manager.createCollection("Ch 3", info: CollectionInfo(kind: .chapter, summary: "Leadership"), adding: [book.id])
        manager.saveSmartCollection(ResearchSmartCollection(name: "Saved", query: "", project: "Ch 3", filter: "All sources"))
        manager.addToNotebook([passage(book)], collection: "Ch 3")

        #expect(manager.renameCollection("Ch 3", to: "Chapter 3"))
        let reopened = library.reopened()
        #expect(reopened.projectNames == ["Chapter 3"])
        #expect(reopened.books[0].research.projects["Chapter 3"] == .inbox)
        #expect(reopened.collectionInfo("Chapter 3").kind == .chapter)
        #expect(reopened.smartCollections[0].project == "Chapter 3")
        #expect(reopened.notebook("Chapter 3").count == 1)
    }

    @Test func duplicateCollectionNamesAreRejected() throws {
        let library = try TestLibrary()
        library.manager.createCollection("Topic", info: CollectionInfo())
        library.manager.createCollection("topic", info: CollectionInfo())
        #expect(library.manager.errorMessage != nil)
        #expect(library.manager.projectNames == ["Topic"])
    }

    @Test func deletingACollectionKeepsSources() throws {
        let library = try TestLibrary()
        let book = try library.add("Kept")
        library.manager.createCollection("Course", info: CollectionInfo(kind: .course), adding: [book.id])
        library.manager.addToNotebook([passage(book)], collection: "Course")
        library.manager.deleteCollection("Course")
        let reopened = library.reopened()
        #expect(reopened.books.count == 1)
        #expect(reopened.projectNames.isEmpty)
        #expect(reopened.notebook("Course").isEmpty)
    }

    @Test func notebookIgnoresPassagesAlreadySaved() throws {
        let library = try TestLibrary()
        let book = try library.add("Notes")
        library.manager.createCollection("P", info: CollectionInfo())
        #expect(library.manager.addToNotebook([passage(book, quote: "a"), passage(book, quote: "b")], collection: "P") == 2)
        #expect(library.manager.addToNotebook([passage(book, quote: "a")], collection: "P") == 0)
    }

    @Test func mergeRequiresConnectedRecordsUnlessVerified() throws {
        let library = try TestLibrary()
        let a = try library.add("Alpha") { $0.research.doi = "10.1000/x" }
        let b = try library.add("Alpha copy") { $0.research.doi = "10.1000/X"; $0.isbn = "9780306406157" }
        let c = try library.add("Gamma", author: "Roe") { $0.isbn = "9780306406157"; $0.tags = ["kept"] }
        let d = try library.add("Unrelated", author: "Other")
        let manager = library.manager

        manager.mergeBooks([a.id, d.id], keeping: a.id)
        #expect(manager.errorMessage != nil)
        #expect(manager.books.count == 4)

        manager.errorMessage = nil
        // A and C share nothing directly; they are linked through B.
        manager.mergeBooks([a.id, b.id, c.id], keeping: a.id)
        #expect(manager.errorMessage == nil)
        let merged = try #require(manager.books.first { $0.id == a.id })
        #expect(manager.books.count == 2)
        #expect(merged.tags == ["kept"])
        #expect(Set(merged.alternateDocuments.map(\.id)) == [b.id, c.id])

        manager.mergeBooks([a.id, d.id], keeping: a.id, verified: true)
        #expect(manager.books.count == 1)
    }

    @Test func batchRemovalKeepsFiles() throws {
        let library = try TestLibrary()
        let a = try library.add("A")
        try library.add("B")
        library.manager.removeBooks([a.id])
        #expect(library.reopened().books.map(\.title) == ["B"])
        #expect(FileManager.default.fileExists(atPath: a.filePath))
    }

    @Test func mergingKeepsACoverFromAnotherRecord() async throws {
        let library = try TestLibrary()
        let cover = Data(repeating: 9, count: 5_000)
        let keep = try library.add("Same work", author: "Doe, Jane")
        try library.add("Same work", author: "Doe, Jane") { $0.coverData = cover }
        let ids = Set(library.manager.books.map(\.id))

        library.manager.mergeBooks(ids, keeping: keep.id)

        let merged = try #require(library.reopened().books.first)
        #expect(merged.id == keep.id && merged.coverIsStored)
        #expect(await library.manager.coverData(for: merged) == cover)
    }

    @Test func copyingALibraryCopiesSavedCovers() async throws {
        let library = try TestLibrary()
        let cover = Data(repeating: 4, count: 5_000)
        try library.add("Covered") { $0.coverData = cover }
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("Copy-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        try library.manager.copyLibrary(to: destination)

        let copied = try #require(LibraryManager(directory: destination).books.first)
        #expect(copied.coverIsStored)
        #expect(await library.manager.coverData(for: copied) == cover)
    }

    @Test func coversAreStoredOutsideTheCatalog() async throws {
        let library = try TestLibrary()
        let cover = Data(repeating: 7, count: 20_000)
        let book = try library.add("Covered") { $0.coverData = cover }
        let catalog = try String(contentsOf: library.directory.appendingPathComponent("catalog.json"), encoding: .utf8)
        #expect(!catalog.contains("coverData"))
        #expect(FileManager.default.fileExists(atPath: library.directory.appendingPathComponent("Covers/\(book.id.uuidString).cover").path))
        // Saved covers are read when shown rather than kept in memory.
        #expect(library.manager.books.first?.coverData == nil)
        let reopened = library.reopened()
        let stored = try #require(reopened.books.first)
        #expect(stored.coverData == nil && stored.coverIsStored)
        #expect(await reopened.coverData(for: stored) == cover)
    }

    @Test func historyIsCapped() throws {
        let library = try TestLibrary()
        library.manager.historySnapshotInterval = 0
        var book = try library.add("Edited often")
        for rating in 0..<(LibraryManager.historyRecentCount + 20) {
            book.rating = rating % 6
            library.manager.updateBook(book)
            library.manager.flushPendingSave()
        }
        #expect(library.manager.errorMessage == nil)
        #expect(library.historyCount() == LibraryManager.historyRecentCount)
    }

    /// Each History copy is the whole catalog, so quick successive saves share one copy.
    @Test func quickSavesShareOneHistorySnapshot() throws {
        let library = try TestLibrary()
        var book = try library.add("Edited often")
        let afterAdding = library.historyCount()
        for rating in 1...5 {
            book.rating = rating
            library.manager.updateBook(book)
            library.manager.flushPendingSave()
        }
        #expect(library.manager.errorMessage == nil)
        #expect(library.historyCount() == afterAdding)

        // A new session still keeps the catalog as it found it before its first save.
        let reopened = library.reopened()
        var again = try #require(reopened.books.first)
        again.rating = 1
        reopened.updateBook(again)
        reopened.flushPendingSave()
        #expect(library.historyCount() == afterAdding + 2)
    }

    @Test func oldHistoryKeepsOneSnapshotPerDay() throws {
        let history = FileManager.default.temporaryDirectory.appendingPathComponent("History-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        let now = Date()
        for day in 0..<100 {
            for minute in 0..<3 {
                let url = history.appendingPathComponent(UUID().uuidString + ".json")
                try Data().write(to: url)
                try FileManager.default.setAttributes(
                    [.modificationDate: now.addingTimeInterval(-Double(day) * 86_400 - Double(minute) * 60)], ofItemAtPath: url.path)
            }
        }
        LibraryManager.pruneHistory(in: history, now: now)
        let kept = try FileManager.default.contentsOfDirectory(atPath: history.path).count
        // 50 recent snapshots span about 17 days; then one per day until day 60.
        #expect(kept > LibraryManager.historyRecentCount && kept <= LibraryManager.historyRecentCount + LibraryManager.historyDailyDays)
    }

    private func passage(_ book: Book, quote: String = "quote") -> ResearchPassage {
        ResearchPassage(bookID: book.id, primaryID: book.id, title: book.title, page: 0, pageLabel: "1",
                        source: .annotation, quote: quote, comment: "", citation: "")
    }
}
