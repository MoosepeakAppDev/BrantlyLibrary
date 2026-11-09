import Foundation
import Testing
@testable import Brantly_Digital_Library

@Suite("Watched folder")
@MainActor
struct WatchedFolderTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BrantlyWatched-" + UUID().uuidString, isDirectory: true)
    private let settings = UserDefaults(suiteName: "BrantlyWatchedTests-" + UUID().uuidString)!

    private func makeWatcher() throws -> WatchedFolderManager {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let watcher = WatchedFolderManager(defaults: settings)
        watcher.importMode = .review
        try watcher.select(folder)
        return watcher
    }

    @discardableResult
    private func write(_ name: String, _ contents: String = "book") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
        return url
    }

    /// Two scans: the first records sizes, the second offers files whose size held steady.
    private func scanTwice(_ watcher: WatchedFolderManager, library: TestLibrary) async {
        await watcher.scan(importer: FileImporter(), library: library.manager)
        await watcher.scan(importer: FileImporter(), library: library.manager)
    }

    @Test func offersFilesOnlyAfterTheyFinishCopying() async throws {
        let library = try TestLibrary()
        let watcher = try makeWatcher()
        try write("Sandworm.pdf")
        await watcher.scan(importer: FileImporter(), library: library.manager)
        #expect(watcher.pendingFiles.isEmpty)
        await watcher.scan(importer: FileImporter(), library: library.manager)
        #expect(watcher.pendingFiles.map(\.lastPathComponent) == ["Sandworm.pdf"])
    }

    @Test func handledFilesAreNotOfferedAgainAfterARestart() async throws {
        let library = try TestLibrary()
        let watcher = try makeWatcher()
        try write("Sandworm.pdf")
        await scanTwice(watcher, library: library)
        watcher.markHandled(watcher.pendingFiles)
        #expect(watcher.pendingFiles.isEmpty)

        // A new launch reads what was handled from saved settings.
        let relaunched = WatchedFolderManager(defaults: settings)
        relaunched.importMode = .review
        try relaunched.select(folder)
        await scanTwice(relaunched, library: library)
        #expect(relaunched.pendingFiles.isEmpty)
    }

    @Test func renamedOrCopiedFilesAreRecognizedByContent() async throws {
        let library = try TestLibrary()
        let watcher = try makeWatcher()
        try write("Sandworm.pdf", "same contents")
        await scanTwice(watcher, library: library)
        watcher.markHandled(watcher.pendingFiles)

        try write("Copies/Sandworm (1).pdf", "same contents")
        try write("Different Book.epub", "other contents")
        await scanTwice(watcher, library: library)
        #expect(watcher.pendingFiles.map(\.lastPathComponent) == ["Different Book.epub"])
    }

    @Test func subfoldersCanBeExcluded() async throws {
        let library = try TestLibrary()
        let watcher = try makeWatcher()
        watcher.includesSubfolders = false
        try write("Nested/Inside.pdf")
        try write("Top.pdf")
        await scanTwice(watcher, library: library)
        #expect(watcher.pendingFiles.map(\.lastPathComponent) == ["Top.pdf"])
    }

    @Test func ignoringSkipsWaitingFilesAndStoppingForgetsTheFolder() async throws {
        let library = try TestLibrary()
        let watcher = try makeWatcher()
        try write("Notes.txt")
        try write("Book.mobi")
        await scanTwice(watcher, library: library)
        #expect(watcher.pendingFiles.map(\.lastPathComponent) == ["Book.mobi"])
        watcher.ignorePending()
        await scanTwice(watcher, library: library)
        #expect(watcher.pendingFiles.isEmpty)

        watcher.stopWatching()
        #expect(watcher.folderURL == nil)
        #expect(!watcher.isEnabled)
        #expect(WatchedFolderManager(defaults: settings).folderURL == nil)
    }
}
