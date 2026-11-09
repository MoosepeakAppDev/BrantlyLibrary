import Foundation
import Testing
@testable import Brantly_Digital_Library

@Suite("Library sync")
@MainActor
struct LibrarySyncTests {
    @Test func loadsChangesMadeByAnotherDevice() async throws {
        let test = try TestLibrary()
        let monitor = LibrarySyncMonitor()

        // A second session on the same folder stands in for another device saving a change.
        let other = test.reopened()
        var book = ReferenceImporter.emptyRecord()
        book.title = "Added elsewhere"
        try other.addBook(book)
        #expect(test.manager.books.isEmpty)

        await monitor.sync(library: test.manager)

        #expect(test.manager.books.map(\.title) == ["Added elsewhere"])
        #expect(monitor.notice != nil)
        // A temporary folder is not in iCloud Drive, so only reloading applies.
        #expect(monitor.state == .notTracked)
        #expect(monitor.lastSynced != nil)
    }

    @Test func leavesTheLibraryAloneWhenNothingChanged() async throws {
        let test = try TestLibrary()
        try test.manager.addBook(ReferenceImporter.emptyRecord())
        let monitor = LibrarySyncMonitor()

        await monitor.sync(library: test.manager)

        #expect(test.manager.books.count == 1)
        #expect(monitor.notice == nil)
    }

    @Test func doesNotReloadWhileAnImportRuns() async throws {
        let test = try TestLibrary()
        let other = test.reopened()
        try other.addBook(ReferenceImporter.emptyRecord())
        let monitor = LibrarySyncMonitor()

        await monitor.sync(library: test.manager, canReload: false)

        #expect(test.manager.books.isEmpty)
        #expect(monitor.notice == nil)
    }

    @Test func automaticSyncsAreSkippedRightAfterOne() async throws {
        let test = try TestLibrary()
        let monitor = LibrarySyncMonitor()
        await monitor.sync(library: test.manager)
        let first = try #require(monitor.lastSynced)

        await monitor.sync(library: test.manager, force: false)

        #expect(monitor.lastSynced == first)
    }

    @Test func describesWhereALibraryLives() throws {
        let test = try TestLibrary()
        #expect(test.manager.locationDescription.title == "Folder on this device")
    }
}
