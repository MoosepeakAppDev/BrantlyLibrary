import Foundation
import Testing
@testable import Brantly_Digital_Library

@Suite("Reader annotations")
struct ReaderAnnotationsTests {
    @Test func storesAnnotationsInsideLibrary() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReaderAnnotations-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bookID = UUID()
        let annotation = ReaderAnnotation(
            bookID: bookID,
            chapterID: "OPS/chapter.xhtml",
            chapterTitle: "Chapter One",
            quote: "A durable passage",
            note: "Important",
            created: Date(timeIntervalSince1970: 100),
            style: "highlight",
            colorHex: "#FFD84D",
            tags: ["evidence"],
            prefix: "before ",
            suffix: " after"
        )
        let store = ReaderAnnotationStore(libraryDirectory: root)

        try store.save([annotation], bookID: bookID)
        let loaded = try store.load(bookID: bookID)

        #expect(loaded == [annotation])
        #expect(store.fileURL(bookID: bookID).path.hasPrefix(root.path))
    }

    @Test func decodesLegacyEPUBAnnotation() throws {
        let id = UUID()
        let json = """
        {
          "id": "\(id.uuidString)",
          "chapterID": "OPS/legacy.xhtml",
          "chapterTitle": "Legacy",
          "quote": "Old highlight",
          "note": "",
          "created": 100,
          "style": "underline"
        }
        """
        let annotation = try JSONDecoder().decode(
            ReaderAnnotation.self,
            from: Data(json.utf8)
        )

        #expect(annotation.id == id)
        #expect(annotation.format == .epub)
        #expect(annotation.chapterID == "OPS/legacy.xhtml")
        #expect(annotation.modified == annotation.created)
        #expect(annotation.tags.isEmpty)
    }

    @Test func EPUBAnchorsRoundTrip() throws {
        let annotation = ReaderAnnotation(
            chapterID: "OPS/chapter.xhtml",
            chapterTitle: "Chapter",
            quote: "repeated passage",
            note: "",
            style: "highlight",
            colorHex: "#82D99A",
            prefix: "unique words before ",
            suffix: " unique words after",
            startPath: "3/1/0",
            startOffset: 20,
            endPath: "3/1/0",
            endOffset: 36
        )

        let decoded = try JSONDecoder().decode(
            ReaderAnnotation.self,
            from: JSONEncoder().encode(annotation)
        )

        #expect(decoded == annotation)
        #expect(decoded.startPath == "3/1/0")
        #expect(decoded.startOffset == 20)
        #expect(decoded.colorHex == "#82D99A")
    }

    @Test func replacingOneFormatPreservesTheOther() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MixedAnnotations-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bookID = UUID()
        let epub = ReaderAnnotation(
            bookID: bookID,
            chapterID: "OPS/chapter.xhtml",
            chapterTitle: "Chapter",
            quote: "EPUB",
            note: ""
        )
        let pdf = ReaderAnnotation(
            bookID: bookID,
            pageIndex: 4,
            quote: "PDF",
            note: ""
        )
        let store = ReaderAnnotationStore(libraryDirectory: root)

        try store.save([epub], bookID: bookID, replacing: .epub)
        try store.save([pdf], bookID: bookID, replacing: .pdf)

        let loaded = try store.load(bookID: bookID)
        #expect(Set(loaded.map(\.format)) == [.epub, .pdf])
    }

    @Test func supportsPDFLocations() throws {
        let bookID = UUID()
        let annotation = ReaderAnnotation(
            bookID: bookID,
            pageIndex: 12,
            quote: "PDF passage",
            note: "Review this",
            style: "highlight"
        )

        let decoded = try JSONDecoder().decode(
            ReaderAnnotation.self,
            from: JSONEncoder().encode(annotation)
        )

        #expect(decoded == annotation)
        #expect(decoded.format == .pdf)
        #expect(decoded.pageIndex == 12)
    }
}
