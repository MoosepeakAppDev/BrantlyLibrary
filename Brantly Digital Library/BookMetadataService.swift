import Foundation
import PDFKit
import AppKit
import ImageIO
import UniformTypeIdentifiers
import zlib
import Vision

struct ExtractedMetadata: Sendable {
    var title: String?
    var author: String?
    var publicationDate: String?
    var publisher: String?
    var isbn: String?
    var coverData: Data?
    var publicationPlace: String?
    var copyrightYear: String?
    var lookupMessage: String?

    nonisolated func fillingGaps(from fallback: ExtractedMetadata) -> ExtractedMetadata {
        var result = self
        result.title = result.title ?? fallback.title
        result.author = result.author ?? fallback.author
        result.publicationDate = result.publicationDate ?? fallback.publicationDate
        result.publisher = result.publisher ?? fallback.publisher
        result.isbn = result.isbn ?? fallback.isbn
        result.coverData = result.coverData ?? fallback.coverData
        result.publicationPlace = result.publicationPlace ?? fallback.publicationPlace
        result.copyrightYear = result.copyrightYear ?? fallback.copyrightYear
        result.lookupMessage = result.lookupMessage ?? fallback.lookupMessage
        return result
    }

    func applying(to book: Book) -> Book {
        var result = book
        if let title { result.title = title }
        if let author { result.author = author }
        if let publicationDate { result.publicationDateText = publicationDate }
        if let publisher { result.publisher = publisher }
        if let isbn { result.isbn = isbn }
        if let coverData { result.coverData = coverData }
        if let publicationPlace { result.publicationPlace = publicationPlace }
        if let copyrightYear { result.copyrightYear = copyrightYear }
        return result
    }
}

enum MetadataError: LocalizedError {
    case unreadable, unsupported, noMatch, invalidISBN

    var errorDescription: String? {
        switch self {
        case .unreadable: "The file’s metadata could not be read."
        case .unsupported: "Embedded metadata extraction currently supports PDF, EPUB, and KEPUB. You can enter an ISBN to look up other books."
        case .noMatch: "No metadata was found for this ISBN."
        case .invalidISBN: "Enter a valid ISBN-10 or ISBN-13."
        }
    }
}

enum BookMetadataService {
    // All file parsing and thumbnail work runs away from the UI actor.
    nonisolated static func extract(url: URL, format: BookFormat) async throws -> ExtractedMetadata {
        var metadata = try await Task.detached(priority: .utility) {
            switch format {
            case .pdf: return try pdf(url)
            case .epub, .kepub: return try epub(url)
            default: throw MetadataError.unsupported
            }
        }.value
        if let isbn = metadata.isbn {
            do {
                let online = try await OpenLibraryService().fetchMetadata(isbn: isbn)
                metadata = metadata.fillingGaps(from: online)
                metadata.lookupMessage = "ISBN lookup completed; embedded metadata and opening-page details were kept."
            } catch {
                metadata.lookupMessage = "Local details retained. ISBN lookup: \(error.localizedDescription)"
            }
        }
        return metadata
    }

    nonisolated static func clean(_ value: String?) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    nonisolated static func normalizedISBN(_ value: String) -> String? {
        let text = value.uppercased().replacingOccurrences(of: "URN:ISBN:", with: "")
            .replacingOccurrences(of: "ISBN:", with: "")
            .filter { !$0.isWhitespace && $0 != "-" }
        let digits = text.map { $0 == "X" ? 10 : ($0.wholeNumberValue ?? -1) }
        if digits.count == 13, digits.allSatisfy({ (0...9).contains($0) }),
           text.hasPrefix("978") || text.hasPrefix("979") {
            return digits.enumerated().reduce(0) { $0 + $1.element * ($1.offset.isMultiple(of: 2) ? 1 : 3) }.isMultiple(of: 10) ? text : nil
        }
        if digits.count == 10, digits.prefix(9).allSatisfy({ (0...9).contains($0) }),
           (0...10).contains(digits[9]) {
            return digits.enumerated().reduce(0) { $0 + $1.element * (10 - $1.offset) }.isMultiple(of: 11) ? text : nil
        }
        return nil
    }

    nonisolated static func thumbnail(_ data: Data) -> Data? {
        guard data.count <= 20_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 480,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    nonisolated fileprivate static func pdf(_ url: URL) throws -> ExtractedMetadata {
        guard let document = PDFDocument(url: url), !document.isLocked else { throw MetadataError.unreadable }
        let attributes = document.documentAttributes ?? [:]
        var result = ExtractedMetadata(
            title: clean(attributes[PDFDocumentAttribute.titleAttribute] as? String),
            author: clean(attributes[PDFDocumentAttribute.authorAttribute] as? String)
        )
        // XMP dc:date describes the publication; PDF CreationDate only describes the file.
        if let cg = CGPDFDocument(url as CFURL), let catalog = cg.catalog {
            var stream: CGPDFStreamRef?
            if CGPDFDictionaryGetStream(catalog, "Metadata", &stream), let stream {
                var encoding = CGPDFDataFormat.raw
                if let data = CGPDFStreamCopyData(stream, &encoding), CFDataGetLength(data) < 2_000_000,
                   let xml = try? XMLDocument(data: data as Data, options: [.nodeLoadExternalEntitiesNever]) {
                    result.title = result.title ?? xml.firstText("//*[local-name()='title']//*[local-name()='li'][1]")
                    let authors = xml.texts("//*[local-name()='creator']//*[local-name()='li']")
                    if result.author == nil, !authors.isEmpty { result.author = authors.joined(separator: ", ") }
                    result.publicationDate = xml.firstText("//*[local-name()='date']//*[local-name()='li'][1]")
                        ?? xml.firstText("//*[local-name()='date' and not(*)]")
                    result.publisher = xml.firstText("//*[local-name()='publisher']//*[local-name()='li'][1]")
                    result.isbn = xml.texts("//*[local-name()='identifier' or local-name()='ISBN']").compactMap(normalizedISBN).first
                }
            }
        }
        let openingText = (0..<min(document.pageCount, 2)).compactMap { index -> String? in
            guard let page = document.page(at: index) else { return nil }
            let text = page.string ?? ""
            // Image-only copyright pages need OCR; use selectable text whenever available.
            if text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 30 { return text }
            let image = page.thumbnail(of: NSSize(width: 1600, height: 2200), for: .cropBox)
            guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return text }
            return (try? recognizeText(in: cgImage)) ?? text
        }.joined(separator: "\n")
        result = result.fillingGaps(from: parseOpeningPages(openingText))
        if let image = document.page(at: 0)?.thumbnail(of: NSSize(width: 320, height: 480), for: .cropBox),
           let data = image.tiffRepresentation { result.coverData = thumbnail(data) }
        return result
    }

    nonisolated static func recognizeText(in image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap {
            guard let candidate = $0.topCandidates(1).first, candidate.confidence >= 0.5 else { return nil }
            return candidate.string
        }.joined(separator: "\n")
    }

    // Conservative English-label heuristics avoid treating printers or copyright owners
    // as publishers. Copyright years stay separate from publication dates.
    nonisolated static func parseOpeningPages(_ text: String) -> ExtractedMetadata {
        let text = String(text.prefix(40_000))
            .replacingOccurrences(of: "\u{00AD}", with: "")
            .replacingOccurrences(of: "–", with: "-")
        func captures(_ pattern: String) -> [String] {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
            return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
                guard let range = Range($0.range(at: 1), in: text) else { return nil }
                return clean(String(text[range]))
            }
        }
        func unique(_ values: [String]) -> String? {
            let distinct = Array(Set(values))
            return distinct.count == 1 ? distinct.first : nil
        }
        let isbns = captures(#"(?i)\bISBN(?:-1[03])?[ \t:]*((?:97[89][ \t-]*)?(?:[0-9][ \t-]*){9}[0-9Xx])(?![0-9])"#)
            .compactMap(normalizedISBN)
        // An ISBN-10 and its equivalent ISBN-13 identify the same edition.
        let editions = Set(isbns.map { isbn -> String in
            guard isbn.count == 10 else { return isbn }
            let prefix = "978" + isbn.prefix(9)
            let sum = prefix.enumerated().reduce(0) { $0 + ($1.element.wholeNumberValue ?? 0) * ($1.offset.isMultiple(of: 2) ? 1 : 3) }
            return prefix + String((10 - sum % 10) % 10)
        })
        var result = ExtractedMetadata(
            title: unique(captures(#"(?im)^[ \t]*Title[ \t]*:[ \t]*([^\r\n]{2,200})$"#)),
            author: unique(captures(#"(?im)^[ \t]*(?:Author|Written by)[ \t]*:[ \t]*([^\r\n]{2,150})$"#)),
            publicationDate: unique(captures(#"(?im)^[ \t]*(?:First published|Published|Publication date)[ \t:]*(?:in[ \t]+)?((?:18|19|20)\d{2}(?:-\d{2}(?:-\d{2})?)?)[ \t.]*$"#)),
            publisher: unique(captures(#"(?im)^[ \t]*(?:Publisher[ \t]*:|(?:First )?Published by[ \t:]*)(?:[ \t]*\r?\n)?[ \t]*([^\r\n]{2,150})$"#))
        )
        if editions.count == 1 { result.isbn = editions.first }
        if editions.count > 1 { result.lookupMessage = "Multiple edition ISBNs found. Choose the matching ISBN before lookup." }
        result.publicationPlace = unique(captures(#"(?im)^[ \t]*(?:Place of publication|Publication place|Publisher location)[ \t]*:[ \t]*([^\r\n]{2,100})$"#))
        result.copyrightYear = unique(captures(#"(?im)(?:Copyright[ \t]*(?:©|\(c\))?|©)[ \t]*((?:18|19|20)\d{2})(?![ \t]*[-,][ \t]*\d)"#))
        result.publicationDate = result.publicationDate ?? unique(captures(#"(?im)^[ \t]*(?:First )?Published[ \t]+(?:in[ \t]+)?((?:18|19|20)\d{2})[ \t]+by\b"#))
        result.publisher = result.publisher ?? unique(captures(#"(?im)^[ \t]*(?:First )?Published[ \t]+(?:in[ \t]+)?(?:18|19|20)\d{2}[ \t]+by[ \t]+([^\r\n]{2,150})$"#))
        result.publicationPlace = result.publicationPlace ?? unique(captures(#"(?im)^[ \t]*Published in[ \t]+([^\r\n]{2,100}?)[ \t]+by[ \t]+"#))
        result.publisher = result.publisher ?? unique(captures(#"(?im)^[ \t]*Published in[ \t]+[^\r\n]{2,100}?[ \t]+by[ \t]+([^\r\n]{2,150})$"#))
        return result
    }

    nonisolated fileprivate static func epub(_ url: URL) throws -> ExtractedMetadata {
        let archive = try MetadataZIP(url: url)
        let container = try XMLDocument(data: archive.read("META-INF/container.xml"), options: [.nodeLoadExternalEntitiesNever])
        guard let packagePath = container.firstText("//*[local-name()='rootfile']/@full-path") else { throw MetadataError.unreadable }
        let package = try XMLDocument(data: archive.read(packagePath), options: [.nodeLoadExternalEntitiesNever])
        let prefix = "//*[local-name()='metadata']"
        let authors = package.texts(prefix + "/*[local-name()='creator']")
        var result = ExtractedMetadata(
            title: package.firstText(prefix + "/*[local-name()='title']"),
            author: authors.isEmpty ? nil : authors.joined(separator: ", "),
            publicationDate: package.firstText(prefix + "/*[local-name()='date']"),
            publisher: package.firstText(prefix + "/*[local-name()='publisher']"),
            isbn: package.texts(prefix + "/*[local-name()='identifier']").compactMap(normalizedISBN).first
        )
        let items = (try? package.nodes(forXPath: "//*[local-name()='manifest']/*[local-name()='item']")) ?? []
        let legacyID = package.firstText(prefix + "/*[local-name()='meta'][@name='cover']/@content")
        let cover = items.compactMap { $0 as? XMLElement }.first {
            ($0.attribute(forName: "properties")?.stringValue?.split(separator: " ").contains("cover-image") ?? false) ||
            (legacyID != nil && $0.attribute(forName: "id")?.stringValue == legacyID)
        }
        if let href = cover?.attribute(forName: "href")?.stringValue {
            let base = URL(fileURLWithPath: "/" + packagePath).deletingLastPathComponent()
            let path = base.appendingPathComponent(href.removingPercentEncoding ?? href).standardized.path
            if let data = try? archive.read(String(path.dropFirst())) { result.coverData = thumbnail(data) }
        }
        let openingIDs = package.texts("//*[local-name()='spine']/*[local-name()='itemref']/@idref").prefix(2)
        var sections: [String] = []
        for id in openingIDs {
            guard let item = items.compactMap({ $0 as? XMLElement }).first(where: { $0.attribute(forName: "id")?.stringValue == id }),
                  let href = item.attribute(forName: "href")?.stringValue else { continue }
            let base = URL(fileURLWithPath: "/" + packagePath).deletingLastPathComponent()
            let path = base.appendingPathComponent(href.removingPercentEncoding ?? href).standardized.path
            if let data = try? archive.read(String(path.dropFirst())),
               let section = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]) {
                sections.append(section.texts("//*[local-name()='p' or local-name()='h1' or local-name()='h2' or local-name()='div'][not(*[local-name()='p' or local-name()='div'])]").joined(separator: "\n"))
            }
        }
        result = result.fillingGaps(from: parseOpeningPages(sections.joined(separator: "\n")))
        return result
    }
}

private extension XMLDocument {
    nonisolated func texts(_ xpath: String) -> [String] {
        ((try? nodes(forXPath: xpath)) ?? []).compactMap { BookMetadataService.clean($0.stringValue) }
    }

    nonisolated func firstText(_ xpath: String) -> String? { texts(xpath).first }
}

// Reads only requested ZIP members in memory. It never extracts paths onto disk.
// EPUB uses stored or raw-DEFLATE entries; ZIP64 and encrypted entries fail gracefully.
private struct MetadataZIP {
    let data: Data

    nonisolated init(url: URL) throws {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 512_000_000 else { throw MetadataError.unreadable }
        data = try Data(contentsOf: url, options: .mappedIfSafe)
    }

    nonisolated private func integer(_ offset: Int, _ count: Int) throws -> Int {
        guard offset >= 0, offset <= data.count - count else { throw MetadataError.unreadable }
        return (0..<count).reduce(0) { $0 | Int(data[offset + $1]) << (8 * $1) }
    }

    nonisolated func read(_ name: String) throws -> Data {
        guard data.count >= 22 else { throw MetadataError.unreadable }
        var end: Int?
        for offset in stride(from: data.count - 22, through: max(0, data.count - 65_557), by: -1) {
            if try integer(offset, 4) == 0x06054b50,
               offset + 22 + (try integer(offset + 20, 2)) == data.count { end = offset; break }
        }
        guard let end, try integer(end + 4, 2) == 0, try integer(end + 6, 2) == 0 else { throw MetadataError.unreadable }
        let count = try integer(end + 10, 2)
        var offset = try integer(end + 16, 4)
        guard count < 65535 else { throw MetadataError.unreadable }
        for _ in 0..<count {
            guard try integer(offset, 4) == 0x02014b50 else { throw MetadataError.unreadable }
            let length = try integer(offset + 28, 2)
            let extra = try integer(offset + 30, 2)
            let comment = try integer(offset + 32, 2)
            guard offset + 46 + length + extra + comment <= data.count else { throw MetadataError.unreadable }
            let entryName = String(data: data.subdata(in: offset + 46..<offset + 46 + length), encoding: .utf8)
            if entryName == name {
                let flags = try integer(offset + 8, 2)
                let method = try integer(offset + 10, 2)
                let compressed = try integer(offset + 20, 4)
                let expanded = try integer(offset + 24, 4)
                let local = try integer(offset + 42, 4)
                guard flags & 1 == 0, expanded > 0, expanded <= 20_000_000, compressed <= 20_000_000,
                      try integer(local, 4) == 0x04034b50 else { throw MetadataError.unreadable }
                let start = try local + 30 + integer(local + 26, 2) + integer(local + 28, 2)
                guard start <= data.count, compressed <= data.count - start else { throw MetadataError.unreadable }
                let input = data.subdata(in: start..<start + compressed)
                let output: Data
                if method == 0 {
                    guard compressed == expanded else { throw MetadataError.unreadable }
                    output = input
                } else if method == 8 {
                    var buffer = Data(count: expanded)
                    var stream = z_stream()
                    guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw MetadataError.unreadable }
                    defer { inflateEnd(&stream) }
                    let status = input.withUnsafeBytes { source in
                        buffer.withUnsafeMutableBytes { destination in
                            stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: Bytef.self).baseAddress)
                            stream.avail_in = uInt(compressed)
                            stream.next_out = destination.bindMemory(to: Bytef.self).baseAddress
                            stream.avail_out = uInt(expanded)
                            return inflate(&stream, Z_FINISH)
                        }
                    }
                    guard status == Z_STREAM_END, stream.total_out == expanded, stream.total_in == compressed else { throw MetadataError.unreadable }
                    output = buffer
                } else { throw MetadataError.unreadable }
                let expected = try integer(offset + 16, 4)
                let checksum = output.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(output.count)) }
                guard checksum == expected else { throw MetadataError.unreadable }
                return output
            }
            offset += 46 + length + extra + comment
        }
        throw MetadataError.unreadable
    }
}
