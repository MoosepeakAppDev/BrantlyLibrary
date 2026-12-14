import Foundation
import Testing
@testable import Brantly_Digital_Library

@Suite("EPUB reader")
struct EPUBReaderTests {
    @Test func readsSpineOrderTitlesTextAndResources() throws {
        let id = UUID()
        let epub = try makeEPUB(entries: [
            "mimetype": Data("application/epub+zip".utf8),
            "META-INF/container.xml": Data(containerXML.utf8),
            "OPS/package.opf": Data(packageXML.utf8),
            "OPS/styles/book.css": Data("body { font-family: serif; }".utf8),
            "OPS/images/cover.png": Data([0x89, 0x50, 0x4e, 0x47]),
            "OPS/text/second.xhtml": Data(chapter(title: "Second", body: "A later chapter about archives.").utf8),
            "OPS/text/first.xhtml": Data(chapter(title: "First", body: "The opening chapter contains searchable libraries.").utf8)
        ])
        defer { try? FileManager.default.removeItem(at: epub.deletingLastPathComponent()) }

        let chapters = try EPUBArchiveLoader.load(url: epub, bookID: id)

        #expect(chapters.map(\.title) == ["First", "Second"])
        #expect(chapters[0].searchableText.contains("searchable libraries"))
        #expect(FileManager.default.fileExists(atPath: chapters[0].fileURL.path))
        #expect(FileManager.default.fileExists(atPath: chapters[0].readAccessURL.appendingPathComponent("OPS/styles/book.css").path))
        #expect(FileManager.default.fileExists(atPath: chapters[0].readAccessURL.appendingPathComponent("OPS/images/cover.png").path))
        try? FileManager.default.removeItem(at: chapters[0].readAccessURL)
    }

    @Test func rejectsUnsafeArchivePaths() {
        #expect(EPUBArchiveLoader.safeRelativePath("../outside.txt") == nil)
        #expect(EPUBArchiveLoader.safeRelativePath("OPS/../../outside.txt") == nil)
        #expect(EPUBArchiveLoader.safeRelativePath("/absolute/file.txt") == nil)
        #expect(EPUBArchiveLoader.safeRelativePath("OPS\\outside.txt") == nil)
        #expect(EPUBArchiveLoader.safeRelativePath("OPS/text/chapter.xhtml") == "OPS/text/chapter.xhtml")
    }

    @Test func reusesExtractionWhileSourceIsUnchanged() throws {
        let id = UUID()
        let epub = try makeEPUB(entries: [
            "mimetype": Data("application/epub+zip".utf8),
            "META-INF/container.xml": Data(containerXML.utf8),
            "OPS/package.opf": Data(packageXML.utf8),
            "OPS/text/first.xhtml": Data(chapter(title: "First", body: "Cached chapter").utf8),
            "OPS/text/second.xhtml": Data(chapter(title: "Second", body: "Still cached").utf8)
        ])
        defer { try? FileManager.default.removeItem(at: epub.deletingLastPathComponent()) }
        let first = try EPUBArchiveLoader.load(url: epub, bookID: id)
        let sentinel = first[0].readAccessURL.appendingPathComponent("reuse-sentinel")
        try Data("kept".utf8).write(to: sentinel)

        let second = try EPUBArchiveLoader.load(url: epub, bookID: id)

        #expect(first[0].readAccessURL == second[0].readAccessURL)
        #expect(FileManager.default.fileExists(atPath: sentinel.path))
        try? FileManager.default.removeItem(at: first[0].readAccessURL.deletingLastPathComponent())
    }

    @Test func annotationRoundTrips() throws {
        let annotation = EPUBAnnotation(
            id: UUID(),
            chapterID: "OPS/chapter.xhtml",
            chapterTitle: "Chapter One",
            quote: "Selected passage",
            note: "My note",
            created: Date(timeIntervalSince1970: 100)
        )

        let decoded = try JSONDecoder().decode(EPUBAnnotation.self, from: JSONEncoder().encode(annotation))

        #expect(decoded == annotation)
    }

    private var containerXML: String {
        """
        <?xml version="1.0"?>
        <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
          <rootfiles><rootfile full-path="OPS/package.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """
    }

    private var packageXML: String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Test Book</dc:title></metadata>
          <manifest>
            <item id="first" href="text/first.xhtml" media-type="application/xhtml+xml"/>
            <item id="second" href="text/second.xhtml" media-type="application/xhtml+xml"/>
            <item id="css" href="styles/book.css" media-type="text/css"/>
          </manifest>
          <spine><itemref idref="first"/><itemref idref="second"/></spine>
        </package>
        """
    }

    private func chapter(title: String, body: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>\(title)</title><link rel="stylesheet" href="../styles/book.css"/></head><body><h1>\(title)</h1><p>\(body)</p></body></html>
        """
    }

    private func makeEPUB(entries: [String: Data]) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("test.epub")
        var output = Data()
        var central = Data()
        var count: UInt16 = 0

        for name in entries.keys.sorted() {
            guard let bytes = entries[name], let nameData = name.data(using: .utf8) else { continue }
            let offset = UInt32(output.count)
            let checksum = crc32(bytes)
            output.appendLittleEndian(UInt32(0x04034b50))
            output.appendLittleEndian(UInt16(20)); output.appendLittleEndian(UInt16(0)); output.appendLittleEndian(UInt16(0))
            output.appendLittleEndian(UInt16(0)); output.appendLittleEndian(UInt16(0)); output.appendLittleEndian(checksum)
            output.appendLittleEndian(UInt32(bytes.count)); output.appendLittleEndian(UInt32(bytes.count))
            output.appendLittleEndian(UInt16(nameData.count)); output.appendLittleEndian(UInt16(0)); output.append(nameData); output.append(bytes)

            central.appendLittleEndian(UInt32(0x02014b50)); central.appendLittleEndian(UInt16(20)); central.appendLittleEndian(UInt16(20))
            central.appendLittleEndian(UInt16(0)); central.appendLittleEndian(UInt16(0)); central.appendLittleEndian(UInt16(0)); central.appendLittleEndian(UInt16(0))
            central.appendLittleEndian(checksum); central.appendLittleEndian(UInt32(bytes.count)); central.appendLittleEndian(UInt32(bytes.count))
            central.appendLittleEndian(UInt16(nameData.count)); central.appendLittleEndian(UInt16(0)); central.appendLittleEndian(UInt16(0))
            central.appendLittleEndian(UInt16(0)); central.appendLittleEndian(UInt16(0)); central.appendLittleEndian(UInt32(0)); central.appendLittleEndian(offset); central.append(nameData)
            count += 1
        }
        let centralOffset = UInt32(output.count)
        output.append(central)
        output.appendLittleEndian(UInt32(0x06054b50)); output.appendLittleEndian(UInt16(0)); output.appendLittleEndian(UInt16(0))
        output.appendLittleEndian(count); output.appendLittleEndian(count); output.appendLittleEndian(UInt32(central.count)); output.appendLittleEndian(centralOffset); output.appendLittleEndian(UInt16(0))
        try output.write(to: url, options: .atomic)
        return url
    }

    private func crc32(_ data: Data) -> UInt32 {
        var crc = UInt32.max
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xedb88320 : 0) }
        }
        return crc ^ UInt32.max
    }
}

private extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}
