import Foundation
import PDFKit
import ImageIO
import UniformTypeIdentifiers
import zlib
import Vision

struct ExtractedMetadata: Sendable {
    var title: String?
    var author: String?
    var editors: String?
    var publicationDate: String?
    var publisher: String?
    var isbn: String?
    var coverData: Data?
    var publicationPlace: String?
    var copyrightYear: String?
    var lookupMessage: String?
    var edition: String?
    var series: String?
    var summary: String?
    var keywords: [String]?
    var classifications: [String]?
    var suggestedCategory: BookCategory?

    nonisolated var hasCoreCatalogGaps: Bool {
        title == nil || (author == nil && editors == nil) || publisher == nil
            || publicationDate == nil || publicationPlace == nil
    }

    nonisolated func fillingGaps(from fallback: ExtractedMetadata) -> ExtractedMetadata {
        var result = self
        result.title = result.title ?? fallback.title
        result.author = result.author ?? fallback.author
        result.editors = result.editors ?? fallback.editors
        result.publicationDate = result.publicationDate ?? fallback.publicationDate
        result.publisher = result.publisher ?? fallback.publisher
        result.isbn = result.isbn ?? fallback.isbn
        result.coverData = result.coverData ?? fallback.coverData
        result.publicationPlace = result.publicationPlace ?? fallback.publicationPlace
        result.copyrightYear = result.copyrightYear ?? fallback.copyrightYear
        result.lookupMessage = result.lookupMessage ?? fallback.lookupMessage
        result.edition = result.edition ?? fallback.edition
        result.series = result.series ?? fallback.series
        result.summary = result.summary ?? fallback.summary
        result.keywords = Self.mergedValues(result.keywords, fallback.keywords)
        result.classifications = Self.mergedValues(result.classifications, fallback.classifications)
        result.suggestedCategory = result.suggestedCategory ?? fallback.suggestedCategory
        return result
    }

    func applying(to book: Book, applyCategorySuggestion: Bool = false) -> Book {
        var result = book
        if let title { result.title = title }
        if let author { result.author = author }
        if let editors { result.research.editors = editors }
        if let publicationDate { result.publicationDateText = publicationDate }
        if let publisher { result.publisher = publisher }
        if let isbn { result.isbn = isbn }
        if let coverData { result.coverData = coverData }
        if let publicationPlace { result.publicationPlace = publicationPlace }
        if let copyrightYear { result.copyrightYear = copyrightYear }
        if let edition { result.research.edition = edition }
        if let series { result.series = series }
        if let summary { result.description = summary }
        if let keywords { result.tags = Self.mergedValues(result.tags, keywords) ?? result.tags }
        if applyCategorySuggestion {
            result = BookCategorySuggester.applySuggestions(
                to: result, classifications: classifications ?? [], catalogHint: suggestedCategory
            )
        }
        return result
    }

    /// Reconciles two catalog records without losing subtitles or additional contributors.
    nonisolated func mergingCatalogRecord(_ other: ExtractedMetadata) -> ExtractedMetadata {
        var result = self.fillingGaps(from: other)
        result.title = Self.preferredTitle(title, other.title)
        result.author = Self.mergedNames(author, other.author)
        result.editors = Self.mergedNames(editors, other.editors)
        if result.editors != nil {
            // Catalogs commonly put an edited volume's editors in their generic creator/author array.
            // Once the edition itself identifies an editor, keep the complete creator list together as editors.
            result.editors = Self.mergedNames(result.editors, result.author)
            result.author = nil
        }
        result.suggestedCategory = BookCategorySuggester.suggest(
            subjects: result.keywords ?? [], classifications: result.classifications ?? [],
            title: result.title, summary: result.summary, publisher: result.publisher,
            isbn: result.isbn, series: result.series
        ) ?? result.suggestedCategory
        return result
    }

    nonisolated private static func preferredTitle(_ first: String?, _ second: String?) -> String? {
        guard let first = BookMetadataService.clean(first) else { return BookMetadataService.clean(second) }
        guard let second = BookMetadataService.clean(second) else { return first }
        let plainFirst = first.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let plainSecond = second.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        if plainSecond.hasPrefix(plainFirst), second.count > first.count { return second }
        if plainFirst.hasPrefix(plainSecond), first.count > second.count { return first }
        return first.count >= second.count ? first : second
    }

    nonisolated private static func mergedNames(_ first: String?, _ second: String?) -> String? {
        let people = [first, second].compactMap { $0 }.flatMap {
            $0.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        var seen: Set<String> = []
        let unique = people.filter { person in
            let folded = person.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            let parts = folded.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            // Catalogs vary between full middle names, initials, and omitted middle names.
            let key = parts.count == 2
                ? parts[0] + "|" + (parts[1].split(separator: " ").first.map(String.init) ?? "")
                : folded
            return seen.insert(key).inserted
        }
        return unique.isEmpty ? nil : unique.joined(separator: "; ")
    }

    nonisolated private static func mergedValues(_ first: [String]?, _ second: [String]?) -> [String]? {
        var seen: Set<String> = []
        let unique = ((first ?? []) + (second ?? [])).filter {
            seen.insert($0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)).inserted
        }
        return unique.isEmpty ? nil : unique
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

/// What a document's opening pages say, gathered once and compared with a record's details.
nonisolated struct DocumentEvidence: Sendable {
    let text: String
    /// The largest-type text on the first page, often the title.
    let heading: String?
    /// The names just below the heading, formatted as the catalog stores them.
    let byline: String?
    private let words: Set<String>

    init(text: String, heading: String?, byline: String?) {
        self.text = text
        self.heading = heading
        self.byline = byline
        words = Set(TitleAnalysis.words(text))
    }

    /// Whether the document shows this title: nearly all its words appear in the opening pages.
    /// Titles that are numbers, dates, or file names have too few words to be confirmed.
    func confirms(title: String) -> Bool {
        let titleWords = TitleAnalysis.words(title).filter { $0.count >= 3 && $0.contains(where: \.isLetter) }
        guard titleWords.count >= 2 || (titleWords.count == 1 && title.split(separator: " ").count == 1) else { return false }
        let found = titleWords.filter(words.contains).count
        return Double(found) / Double(titleWords.count) >= 0.75
    }

    /// Whether the document names one of these authors.
    func confirms(author: String) -> Bool {
        let families = TitleAnalysis.familyNames(author).filter { $0.count >= 2 }
        return !families.isEmpty && families.contains(where: words.contains)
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
                // ISBN identifies a specific edition, so its catalog record is authoritative.
                // Preserve local-only details only when the online edition omits them.
                metadata = online.mergingCatalogRecord(metadata)
                metadata.lookupMessage = "ISBN lookup completed; the matching edition replaced conflicting embedded metadata."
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
                   let xml = try? XMLTreeElement.parse(data as Data) {
                    // XMP stores most Dublin Core values as rdf:li items of an Alt, Seq, or Bag.
                    func items(_ name: String) -> [XMLTreeElement] { xml.all(name).flatMap { $0.descendants("li") } }
                    result.title = result.title ?? firstText(items("title"))
                    let authors = texts(items("creator"))
                    if result.author == nil, !authors.isEmpty { result.author = ReferenceImporter.normalizedNames(authors) }
                    result.publicationDate = firstText(items("date"))
                        ?? firstText(xml.all("date").filter { $0.elementChildren.isEmpty })
                    result.publisher = firstText(items("publisher"))
                    result.isbn = texts(xml.all("identifier", "ISBN")).compactMap(normalizedISBN).first
                }
            }
        }
        result = result.fillingGaps(from: parseOpeningPages(openingPagesText(document)))
        if let image = document.page(at: 0)?.thumbnail(of: CGSize(width: 320, height: 480), for: .cropBox),
           let data = image.imageData { result.coverData = thumbnail(data) }
        return result
    }

    /// The text of a PDF's first six pages, where title, author, and copyright pages sit behind
    /// any series and half-title pages. Pages with no text layer are read with OCR.
    nonisolated static func openingPagesText(_ document: PDFDocument) -> String {
        (0..<min(document.pageCount, 6)).compactMap { index -> String? in
            guard let page = document.page(at: index) else { return nil }
            let text = page.string ?? ""
            // Image-only copyright pages need OCR; use selectable text whenever available.
            if text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 30 { return text }
            let image = page.thumbnail(of: CGSize(width: 1600, height: 2200), for: .cropBox)
            guard let cgImage = image.cgImageRepresentation else { return text }
            return (try? recognizeText(in: cgImage)) ?? text
        }.joined(separator: "\n")
    }

    /// What a PDF's opening pages actually say, to check a record's title and author against
    /// rather than trusting the details stored in the file, which often name a working file
    /// ("07 qxp") or the account that saved it.
    nonisolated static func evidence(at url: URL) -> DocumentEvidence? {
        guard let document = PDFDocument(url: url), !document.isLocked else { return nil }
        let text = openingPagesText(document)
        guard text.filter(\.isLetter).count >= 40 else { return nil }
        let (heading, byline) = headingAndByline(in: document)
        return DocumentEvidence(text: text, heading: heading, byline: byline)
    }

    /// The text set in the largest type on the first page with text, which for articles and
    /// reports is usually the title, and the line of names just below it, usually the authors.
    nonisolated static func headingAndByline(in document: PDFDocument) -> (heading: String?, byline: String?) {
        for index in 0..<min(document.pageCount, 2) {
            guard let text = document.page(at: index)?.attributedString, text.length > 0 else { continue }
            var runs: [(size: CGFloat, range: NSRange, text: String)] = []
            text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                guard let font = value as? PlatformFont else { return }
                runs.append((font.pointSize, range, text.attributedSubstring(from: range).string))
            }
            // Only runs that contain words compete; large page numbers or drop caps do not.
            let wordy = runs.filter { $0.text.filter(\.isLetter).count >= 3 }
            guard let largest = wordy.map(\.size).max() else { continue }
            let headingRuns = runs.filter { abs($0.size - largest) < 0.5 }
            // Repository stamps such as "www.ssoar.info" sometimes share the title's type size.
            let heading = collapsed(headingRuns.map(\.text).joined(separator: " ")
                .replacingOccurrences(of: #"(?i)\b(?:https?://|www\.)\S+"#, with: " ", options: .regularExpression))
            guard heading.count >= 8, heading.count <= 300, heading.split(separator: " ").count >= 2 else { continue }
            let end = headingRuns.map { $0.range.location + $0.range.length }.max() ?? 0
            let rest = (text.string as NSString).substring(from: min(end, text.length))
            let byline = rest.components(separatedBy: .newlines).map(collapsed).filter { !$0.isEmpty }.prefix(4).lazy.compactMap(names(inByline:)).first
            return (heading, byline)
        }
        return (nil, nil)
    }

    /// Authors in a line such as "Steve Hinchliffe and Nick J. Ward" or "A. Smith, B. Jones¹",
    /// formatted as the catalog stores names. Nil when the line does not read as names.
    nonisolated static func names(inByline line: String) -> String? {
        let cleaned = line.filter { !"*†‡§¹²³⁴⁵⁶⁷⁸⁹⁰".contains($0) }.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"^(?i:by)\s+"#, with: "", options: .regularExpression)
        // Affiliations, organizations, and lines such as "Medically reviewed by…" are not bylines.
        guard (4...120).contains(cleaned.count), !cleaned.contains(where: \.isNumber),
              cleaned.range(of: #"(?i)\b(university|department|institute|college|abstract|journal|vol|issue|press|school|centre|center|introduction|chapter|www|http|reviewed|medically|published|updated|posted|photo|copyright|rights|by|national|division|agency|office|ministry|government|committee|council|foundation|association|society|corporation|security|management)\b"#,
                            options: .regularExpression) == nil else { return nil }
        // Commas between names written given-name first separate people, not family and given names.
        let parts = cleaned.replacingOccurrences(of: #"\s*,\s*(?:and\s+)?"#, with: "; ", options: .regularExpression)
            .components(separatedBy: CharacterSet(charactersIn: ";&")).flatMap { $0.components(separatedBy: " and ") }
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let lowercaseParticles: Set<String> = ["van", "von", "de", "der", "den", "da", "di", "du", "la", "le", "bin", "al"]
        let isName: (String) -> Bool = { part in
            let words = part.split(separator: " ")
            return (2...5).contains(words.count) && words.allSatisfy { word in
                lowercaseParticles.contains(word.lowercased()) || word.first?.isUppercase == true
            }
        }
        guard (1...8).contains(parts.count), parts.allSatisfy(isName) else { return nil }
        return clean(ReferenceImporter.normalizedNames(parts))
    }

    private nonisolated static func collapsed(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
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
        let editorLines = captures(#"(?im)^[ \t]*(?:Edited by|Editors?)[ \t]*:?[ \t]*(?:\r?\n[ \t]*)?([^\r\n]{3,200})$"#)
        if !editorLines.isEmpty {
            result.editors = BookMetadataService.clean(ReferenceImporter.normalizedNames(editorLines))
        }
        if editions.count == 1 { result.isbn = editions.first }
        if editions.count > 1 { result.lookupMessage = "Multiple edition ISBNs found. Choose the matching ISBN before lookup." }
        result.publicationPlace = unique(captures(#"(?im)^[ \t]*(?:Place of publication|Publication place|Publisher location)[ \t]*:[ \t]*([^\r\n]{2,100})$"#))
        result.publicationPlace = result.publicationPlace ?? unique(captures(#"(?im)^[ \t]*Description[ \t]*:[ \t]*([^:\r\n]{2,150}?)[ \t]*:[ \t]*[^,\r\n]{2,100},[ \t]*(?:18|19|20)\d{2}\b"#))
        if let place = result.publicationPlace {
            result.publicationPlace = place.replacingOccurrences(of: #"\s*;\s*"#, with: "; ", options: .regularExpression)
        }
        result.copyrightYear = unique(captures(#"(?im)(?:Copyright[ \t]*(?:©|\(c\))?|©)[ \t]*((?:18|19|20)\d{2})(?![ \t]*[-,][ \t]*\d)"#))
        result.publicationDate = result.publicationDate ?? unique(captures(#"(?im)^[ \t]*(?:First )?Published[ \t]+(?:in[ \t]+)?((?:18|19|20)\d{2})[ \t]+by\b"#))
        result.publisher = result.publisher ?? unique(captures(#"(?im)^[ \t]*(?:First )?Published[ \t]+(?:in[ \t]+)?(?:18|19|20)\d{2}[ \t]+by[ \t]+([^\r\n]{2,150})$"#))
        result.publicationPlace = result.publicationPlace ?? unique(captures(#"(?im)^[ \t]*Published in[ \t]+([^\r\n]{2,100}?)[ \t]+by[ \t]+"#))
        result.publisher = result.publisher ?? unique(captures(#"(?im)^[ \t]*Published in[ \t]+[^\r\n]{2,100}?[ \t]+by[ \t]+([^\r\n]{2,150})$"#))
        result.suggestedCategory = BookCategorySuggester.suggest(
            title: result.title, localText: text, publisher: result.publisher, isbn: result.isbn
        )
        return result
    }

    nonisolated fileprivate static func epub(_ url: URL) throws -> ExtractedMetadata {
        let archive = try MetadataZIP(url: url)
        let container = try XMLTreeElement.parse(archive.read("META-INF/container.xml"))
        guard let packagePath = container.all("rootfile").compactMap({ clean($0["full-path"]) }).first else { throw MetadataError.unreadable }
        let package = try XMLTreeElement.parse(archive.read(packagePath))
        func metadata(_ name: String) -> [XMLTreeElement] { package.all("metadata").flatMap { $0.children(name) } }
        let authors = texts(metadata("creator"))
        var result = ExtractedMetadata(
            title: firstText(metadata("title")),
            author: authors.isEmpty ? nil : ReferenceImporter.normalizedNames(authors),
            publicationDate: firstText(metadata("date")),
            publisher: firstText(metadata("publisher")),
            isbn: texts(metadata("identifier")).compactMap(normalizedISBN).first
        )
        let items = package.all("manifest").flatMap { $0.children("item") }
        let legacyID = metadata("meta").filter { $0["name"] == "cover" }.compactMap { clean($0["content"]) }.first
        let cover = items.first {
            ($0["properties"]?.split(separator: " ").contains("cover-image") ?? false) ||
            (legacyID != nil && $0["id"] == legacyID)
        }
        if let href = cover?["href"] {
            let base = URL(fileURLWithPath: "/" + packagePath).deletingLastPathComponent()
            let path = base.appendingPathComponent(href.removingPercentEncoding ?? href).standardized.path
            if let data = try? archive.read(String(path.dropFirst())) { result.coverData = thumbnail(data) }
        }
        let openingIDs = package.all("spine").flatMap { $0.children("itemref") }.compactMap { clean($0["idref"]) }.prefix(2)
        var sections: [String] = []
        for id in openingIDs {
            guard let item = items.first(where: { $0["id"] == id }),
                  let href = item["href"] else { continue }
            let base = URL(fileURLWithPath: "/" + packagePath).deletingLastPathComponent()
            let path = base.appendingPathComponent(href.removingPercentEncoding ?? href).standardized.path
            if let data = try? archive.read(String(path.dropFirst())),
               let section = try? XMLTreeElement.parse(data) {
                // Innermost text blocks only, so nested divs are not read twice.
                let blocks = section.all("p", "h1", "h2", "div").filter { $0.children("p", "div").isEmpty }
                sections.append(texts(blocks).joined(separator: "\n"))
            }
        }
        result = result.fillingGaps(from: parseOpeningPages(sections.joined(separator: "\n")))
        return result
    }
}

private extension BookMetadataService {
    nonisolated static func texts(_ elements: [XMLTreeElement]) -> [String] {
        elements.compactMap { clean($0.stringValue) }
    }

    nonisolated static func firstText(_ elements: [XMLTreeElement]) -> String? { texts(elements).first }
}

// Reads only requested ZIP members in memory. It never extracts paths onto disk.
// EPUB uses stored or raw-DEFLATE entries; ZIP64 and encrypted entries fail gracefully.
struct MetadataZIP {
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

    nonisolated func entryNames() throws -> [String] {
        guard data.count >= 22 else { throw MetadataError.unreadable }
        var end: Int?
        for offset in stride(from: data.count - 22, through: max(0, data.count - 65_557), by: -1) {
            if try integer(offset, 4) == 0x06054b50,
               offset + 22 + (try integer(offset + 20, 2)) == data.count { end = offset; break }
        }
        guard let end, try integer(end + 4, 2) == 0, try integer(end + 6, 2) == 0 else {
            throw MetadataError.unreadable
        }
        let count = try integer(end + 10, 2)
        var offset = try integer(end + 16, 4)
        guard count < 65_535 else { throw MetadataError.unreadable }
        var names: [String] = []
        names.reserveCapacity(count)
        for _ in 0..<count {
            guard try integer(offset, 4) == 0x02014b50 else { throw MetadataError.unreadable }
            let length = try integer(offset + 28, 2)
            let extra = try integer(offset + 30, 2)
            let comment = try integer(offset + 32, 2)
            guard offset + 46 + length + extra + comment <= data.count else { throw MetadataError.unreadable }
            if let name = String(data: data.subdata(in: offset + 46..<offset + 46 + length), encoding: .utf8) {
                names.append(name)
            }
            offset += 46 + length + extra + comment
        }
        return names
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
