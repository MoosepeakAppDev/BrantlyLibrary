import Foundation
import Testing
@testable import Brantly_Digital_Library

@Suite("Reference import at scale")
@MainActor
struct ReferenceImportScaleTests {
    private static let vocabulary = (0..<400).map { "word\($0)" } + ["health", "system", "ukraine", "analysis", "thematic", "care", "war", "policy"]

    private static func randomTitle(_ generator: inout SystemRandomNumberGenerator, words: Int) -> String {
        (0..<words).map { _ in vocabulary.randomElement(using: &generator)! }.joined(separator: " ")
    }

    /// The original comparison of one record against every file, kept here as the reference.
    private static func bruteForceMatch(for title: String, among files: [URL]) -> URL? {
        let titleTokens = ReferenceImportService.matchTokens(title)
        guard titleTokens.count >= 2 else { return nil }
        let scored = files.map { file -> (URL, Double) in
            let fileTokens = ReferenceImportService.matchTokens(file.deletingPathExtension().lastPathComponent)
            guard !fileTokens.isEmpty else { return (file, 0) }
            let overlap = titleTokens.intersection(fileTokens).count
            let coverage = Double(overlap) / Double(titleTokens.count)
            let precision = Double(overlap) / Double(fileTokens.count)
            return (file, coverage * 0.7 + precision * 0.3)
        }.sorted { $0.1 > $1.1 }
        guard let best = scored.first, best.1 >= 0.72,
              scored.count == 1 || best.1 - scored[1].1 >= 0.12 else { return nil }
        return best.0
    }

    @Test func indexedMatchingAgreesWithComparingEveryFile() {
        var generator = SystemRandomNumberGenerator()
        // Filenames are noisy versions of titles, so there are real matches, near misses, and ties.
        var titles: [String] = []
        var files: [URL] = []
        for index in 0..<600 {
            let title = Self.randomTitle(&generator, words: Int.random(in: 2...9, using: &generator))
            titles.append(title)
            var words = title.split(separator: " ").map(String.init)
            if Bool.random(using: &generator), words.count > 3 { words.removeLast() }
            if Bool.random(using: &generator) { words.append("extra\(index % 7)") }
            files.append(URL(fileURLWithPath: "/tmp/\(index)/\(words.joined(separator: " ")).pdf"))
        }
        let matcher = DocumentMatcher(files: files)
        var matched = 0
        for title in titles {
            var book = ReferenceImporter.emptyRecord()
            book.title = title
            let expected = Self.bruteForceMatch(for: title, among: files)
            #expect(matcher.titleMatch(for: book) == expected, "\(title)")
            if expected != nil { matched += 1 }
        }
        #expect(matched > 50, "the sample should include real matches")
    }

    @Test func claimedFilesAreNotMatchedAgain() {
        let files = [URL(fileURLWithPath: "/tmp/Transformational Leadership in Distributed Teams.pdf")]
        var matcher = DocumentMatcher(files: files)
        var book = ReferenceImporter.emptyRecord()
        book.title = "Transformational Leadership in Distributed Teams"
        #expect(matcher.titleMatch(for: book) == files[0])
        matcher.claim(files[0])
        #expect(matcher.titleMatch(for: book) == nil)
        #expect(matcher.unusedFiles.isEmpty)
    }

    @Test func importsThousandsOfRecordsAndPDFsQuickly() async throws {
        let count = 3_000
        let library = try TestLibrary()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BigExport-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("PDFs"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var ris = ""
        for index in 0..<count {
            let title = "Article \(index) about health systems in unit\(index)"
            ris += "TY  - JOUR\nTI  - \(title)\nAU  - Author, A\nPY  - 2020\nER  - \n\n"
            // Papers/ReadCube PDFs are named after the article, not linked from the RIS.
            FileManager.default.createFile(atPath: folder.appendingPathComponent("PDFs/\(title).pdf").path, contents: Data("%PDF-1.4 \(index)".utf8))
        }
        try Data(ris.utf8).write(to: folder.appendingPathComponent("library.ris"))
        var lastMessage = ""

        let clock = ContinuousClock()
        var summary = ReferenceImportSummary()
        let elapsed = try await clock.measure {
            summary = try await ReferenceImportService.importReferences(from: folder, into: library.manager) { message, _ in lastMessage = message }
        }

        print("IMPORT records=\(count) elapsed=\(elapsed)")
        #expect(summary.imported == count)
        #expect(summary.withFiles == count)
        #expect(summary.matchedByDiscovery == count)
        #expect(summary.standaloneFiles == 0)
        #expect(library.manager.books.count == count)
        #expect(lastMessage == "Done")
    }
}
