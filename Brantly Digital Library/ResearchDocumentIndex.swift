import Foundation
import PDFKit
import Vision
import CryptoKit

enum PassageSource: String, Sendable, Codable {
    case text = "Full text", annotation = "Annotation", note = "Research note"
    var symbol: String {
        switch self {
        case .text: "doc.text.magnifyingglass"
        case .annotation: "highlighter"
        case .note: "note.text"
        }
    }
}

struct ResearchPassage: Identifiable, Sendable {
    let id = UUID()
    /// The file containing the passage; may be an alternate version of `primaryID`.
    let bookID: UUID
    let primaryID: UUID
    let title: String
    let page: Int?
    let pageLabel: String
    let source: PassageSource
    /// Highlighted or matched text from the document.
    let quote: String
    /// Annotation comment, tags, or the research-note field name.
    let comment: String
    let citation: String

    var text: String { [quote, comment].filter { !$0.isEmpty }.joined(separator: "\n") }
}

nonisolated struct SearchScope: OptionSet, Sendable {
    let rawValue: Int
    static let fullText = SearchScope(rawValue: 1)
    static let annotations = SearchScope(rawValue: 2)
    static let notes = SearchScope(rawValue: 4)
    static let everything: SearchScope = [.fullText, .annotations, .notes]
}

actor ResearchDocumentIndex {
    private static let maxMatchesPerPage = 12
    private let ocrCache: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("BrantlyOCR", isDirectory: true)

    /// Searches primary sources and their alternate versions. An empty query returns every
    /// annotation and note, which the notebook uses to gather a project's highlights.
    func scan(_ books: [Book], query: String, scope: SearchScope, ocr: Bool,
              progress: @MainActor @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> [ResearchPassage] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var results: [ResearchPassage] = []
        for (position, primary) in books.enumerated() {
            try Task.checkCancellation()
            await progress(position + 1, books.count)
            if scope.contains(.notes) { results += noteHits(primary, query: query) }
            guard scope.contains(.annotations) || (scope.contains(.fullText) && !query.isEmpty) else { continue }
            for file in [primary] + primary.alternateDocuments.map({ $0.book(relativeTo: primary) }) {
                results += try await fileHits(file, primary: primary, query: query, scope: scope, ocr: ocr)
            }
        }
        return results
    }

    private func citation(_ book: Book, quote: String, label: String) -> String {
        let published = book.publicationDateText ?? ""
        let year = published.range(of: #"\b[12]\d{3}\b"#, options: .regularExpression).map { String(published[$0]) } ?? "n.d."
        return "“\(quote)”\n\n\(book.author). \(year). \(book.title)." +
            (label.isEmpty ? "" : " p. \(label).") +
            (book.research.doi.isEmpty ? "" : " https://doi.org/\(book.research.doi)")
    }

    private func noteHits(_ book: Book, query: String) -> [ResearchPassage] {
        let r = book.research
        let fields = [("Research notes", r.notes), ("Question", r.question), ("Framework", r.framework),
                      ("Methods", r.methods), ("Population", r.population), ("Findings", r.findings),
                      ("Limitations", r.limitations), ("Interpretation", r.interpretation)]
        return fields.compactMap { name, value in
            guard !value.isEmpty, query.isEmpty || value.localizedStandardContains(query) else { return nil }
            return ResearchPassage(bookID: book.id, primaryID: book.id, title: book.title, page: nil, pageLabel: "",
                                   source: .note, quote: value, comment: name,
                                   citation: citation(book, quote: value, label: ""))
        }
    }

    private func fileHits(_ file: Book, primary: Book, query: String, scope: SearchScope, ocr: Bool) async throws -> [ResearchPassage] {
        let url = URL(fileURLWithPath: file.filePath)
        guard file.hasFile, file.format == .pdf, let pdf = PDFDocument(url: url) else { return [] }
        var cache = scope.contains(.fullText) && ocr ? loadOCR(for: file, pageCount: pdf.pageCount) : nil
        let cacheCount = cache?.pages.count ?? 0
        var results: [ResearchPassage] = []
        func passage(_ source: PassageSource, quote: String, comment: String, page: Int, label: String) -> ResearchPassage {
            ResearchPassage(bookID: file.id, primaryID: primary.id, title: file.title, page: page, pageLabel: label,
                            source: source, quote: quote, comment: comment,
                            citation: citation(primary, quote: quote, label: label))
        }
        for index in 0..<pdf.pageCount {
            try Task.checkCancellation()
            guard let page = pdf.page(at: index) else { continue }
            let label = page.label ?? String(index + 1)
            if scope.contains(.annotations) {
                for group in Self.annotationGroups(on: page) {
                    let combined = group.quote + "\n" + group.comment
                    guard query.isEmpty || combined.localizedStandardContains(query) else { continue }
                    results.append(passage(.annotation, quote: group.quote, comment: group.comment, page: index, label: label))
                }
            }
            if scope.contains(.fullText), !query.isEmpty {
                var text = page.string ?? ""
                if ocr, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if let cached = cache?.pages[String(index)] {
                        text = cached
                    } else {
                        text = try Self.recognizeText(on: page)
                        cache?.pages[String(index)] = text
                    }
                }
                for snippet in Self.snippets(in: text, matching: query) {
                    results.append(passage(.text, quote: snippet, comment: "", page: index, label: label))
                }
            }
            await Task.yield()
        }
        if let cache, cache.pages.count != cacheCount { saveOCR(cache, for: file) }
        return results
    }

    // MARK: Matching

    /// Every match on a page, with surrounding context. Overlapping matches share one snippet.
    static func snippets(in text: String, matching query: String) -> [String] {
        var snippets: [String] = []
        var searchStart = text.startIndex
        while snippets.count < maxMatchesPerPage,
              let range = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart..<text.endIndex) {
            let start = text.index(range.lowerBound, offsetBy: -120, limitedBy: text.startIndex) ?? text.startIndex
            let end = text.index(range.upperBound, offsetBy: 220, limitedBy: text.endIndex) ?? text.endIndex
            let snippet = text[start..<end].replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespaces)
            snippets.append((start == text.startIndex ? "" : "…") + snippet + (end == text.endIndex ? "" : "…"))
            searchStart = end
        }
        return snippets
    }

    struct AnnotationGroup {
        var quote: String
        var comment: String
    }

    /// Reader highlights are saved one annotation per line. Consecutive lines with the same
    /// style and color are rejoined into the passage the reader actually marked.
    static func annotationGroups(on page: PDFPage) -> [AnnotationGroup] {
        let markups: Set<String> = ["Highlight", "Underline", "StrikeOut"]
        var groups: [AnnotationGroup] = []
        var previousStyle: String?
        var comments: [String] = []
        var tags: [String] = []
        func finishComment() {
            // Only a markup group collects comments; never overwrite a standalone note.
            guard !groups.isEmpty, !comments.isEmpty || !tags.isEmpty else { return }
            groups[groups.count - 1].comment = (comments.map { "Comment: " + $0 } + (tags.isEmpty ? [] : ["Tags: " + tags.joined(separator: ", ")]))
                .joined(separator: "\n")
            comments = []; tags = []
        }
        for annotation in page.annotations {
            let type = annotation.type ?? ""
            let comment = annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "BrantlyComment")) as? String ?? ""
            let tag = annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "BrantlyTags")) as? String ?? ""
            let contents = (annotation.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if markups.contains(type) {
                let style = type + (annotation.color.usingColorSpace(.sRGB).map { "\($0.redComponent)\($0.greenComponent)\($0.blueComponent)" } ?? "")
                if style == previousStyle, !groups.isEmpty {
                    groups[groups.count - 1].quote += " " + contents
                } else {
                    finishComment()
                    groups.append(AnnotationGroup(quote: contents, comment: ""))
                }
                previousStyle = style
                if !comment.isEmpty, !comments.contains(comment) { comments.append(comment) }
                if !tag.isEmpty, !tags.contains(tag) { tags.append(tag) }
            } else if type == "Text" || type == "FreeText", !contents.isEmpty {
                finishComment()
                groups.append(AnnotationGroup(quote: "", comment: "Note: " + contents))
                previousStyle = nil
            }
        }
        finishComment()
        return groups.filter { !$0.quote.isEmpty || !$0.comment.isEmpty }
    }

    // MARK: Identical files

    /// SHA-256 of each primary file, read in chunks so large PDFs are not loaded at once.
    func fileHashes(_ books: [Book], progress: @MainActor @Sendable (Int, Int) -> Void = { _, _ in }) async -> [UUID: String] {
        var result: [UUID: String] = [:]
        for (position, book) in books.enumerated() {
            if Task.isCancelled { break }
            await progress(position + 1, books.count)
            guard book.hasFile, let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: book.filePath)) else { continue }
            defer { try? handle.close() }
            var hasher = SHA256()
            while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
            result[book.id] = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            await Task.yield()
        }
        return result
    }

    // MARK: OCR

    private static func recognizeText(on page: PDFPage) throws -> String {
        let image = page.thumbnail(of: CGSize(width: 1500, height: 2000), for: .cropBox)
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: cgImage).perform([request])
        return request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n") ?? ""
    }

    /// Recognized text is cached on this Mac per managed file, so OCR runs once per scanned page.
    /// Adding annotations rewrites the PDF but not its page images, so the cache is keyed on the
    /// file's identity and page count rather than its modification date.
    private struct OCRCache: Codable {
        var pageCount: Int
        var pages: [String: String]
    }

    private func cacheURL(for file: Book) -> URL? {
        ocrCache?.appendingPathComponent(file.id.uuidString + ".json")
    }

    private func loadOCR(for file: Book, pageCount: Int) -> OCRCache {
        if let cacheURL = cacheURL(for: file), let data = try? Data(contentsOf: cacheURL),
           let saved = try? JSONDecoder().decode(OCRCache.self, from: data), saved.pageCount == pageCount {
            return saved
        }
        return OCRCache(pageCount: pageCount, pages: [:])
    }

    private func saveOCR(_ cache: OCRCache, for file: Book) {
        guard let directory = ocrCache, let url = cacheURL(for: file) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(cache).write(to: url, options: .atomic)
    }
}
