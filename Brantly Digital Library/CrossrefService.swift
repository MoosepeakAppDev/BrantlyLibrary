import Foundation
import PDFKit

enum CrossrefService {
    nonisolated static func normalizedDOI(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "https://doi.org/", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "http://dx.doi.org/", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "doi:", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.range(of: #"^10\.\d+(?:\.\d+)*/\S+$"#, options: .regularExpression) != nil else { return nil }
        return text
    }

    static func detectDOI(in book: Book) -> String? {
        detectDOI(at: URL(fileURLWithPath: book.filePath))
    }

    /// The DOI printed on a PDF's first two pages, if any. Safe to call from background threads.
    nonisolated static func detectDOI(at file: URL) -> String? {
        guard let pdf = PDFDocument(url: file) else { return nil }
        let text = (0..<min(2, pdf.pageCount)).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
        guard let range = text.range(of: #"10\.\d{4,9}/[^\s<>"]+"#, options: .regularExpression) else { return nil }
        return normalizedDOI(String(text[range]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;")))
    }

    static func lookup(_ book: Book) async throws -> Book {
        guard let doi = normalizedDOI(book.research.doi),
              let encoded = doi.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let url = URL(string: "https://api.crossref.org/works/" + encoded) else {
            throw LookupError.invalidDOI
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue("BrantlyDigitalLibrary/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else { throw LookupError.unavailable }
        let work = try JSONDecoder().decode(Envelope.self, from: data).message
        var result = book
        result.research.metadataSource = "Crossref"
        result.research.doi = work.DOI ?? doi
        switch work.type {
        case "journal-article": result.research.kind = .article
        case "book-chapter": result.research.kind = .chapter
        case "dissertation": result.research.kind = .thesis
        case "report", "report-component", "standard": result.research.kind = .report
        case "proceedings-article": result.research.kind = .conference
        case "posted-content": result.research.kind = .preprint
        case "book", "monograph", "edited-book": result.research.kind = .book
        default: break
        }
        if result.title.isEmpty || result.title == URL(fileURLWithPath: result.filePath).deletingPathExtension().lastPathComponent {
            result.title = work.title?.first ?? result.title
        }
        if result.author.isEmpty || result.author.lowercased() == "unknown author" {
            result.author = work.author?.map(\.formatted).joined(separator: "; ") ?? result.author
        }
        if result.research.container.isEmpty { result.research.container = work.containerTitle?.first ?? "" }
        if result.research.volume.isEmpty { result.research.volume = work.volume ?? "" }
        if result.research.issue.isEmpty { result.research.issue = work.issue ?? "" }
        if result.research.pages.isEmpty { result.research.pages = work.page ?? "" }
        if result.research.editors.isEmpty { result.research.editors = work.editor?.map(\.formatted).joined(separator: "; ") ?? "" }
        if result.publisher?.isEmpty ?? true { result.publisher = work.publisher }
        if result.isbn?.isEmpty ?? true { result.isbn = work.ISBN?.first }
        if result.research.issn.isEmpty { result.research.issn = work.ISSN?.first ?? "" }
        if result.description?.isEmpty ?? true, let abstract = work.abstract {
            // Crossref abstracts are JATS XML; keep the text.
            result.description = abstract.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if result.research.container.isEmpty, result.research.kind == .preprint {
            result.research.container = work.publisher ?? ""
        }
        if result.research.url.isEmpty { result.research.url = work.URL ?? "" }
        if result.research.institution.isEmpty, [.thesis, .report].contains(result.research.kind) {
            // Decoded separately so an unexpected shape never fails the whole lookup.
            let extra = try? JSONDecoder().decode(InstitutionEnvelope.self, from: data)
            result.research.institution = extra?.message.institution?.first?.name ?? ""
        }
        if result.publicationDateText?.isEmpty ?? true, let parts = work.published?.dateParts.first {
            // Zero-pad month and day so dates sort and parse consistently: 2015-05-27.
            result.publicationDateText = parts.enumerated().map { $0 == 0 ? String($1) : String(format: "%02d", $1) }.joined(separator: "-")
        }
        return result
    }

    private enum LookupError: LocalizedError {
        case invalidDOI, unavailable
        var errorDescription: String? {
            switch self {
            case .invalidDOI: "Enter a valid DOI."
            case .unavailable: "Crossref could not retrieve this DOI. Check it and try again."
            }
        }
    }
    private struct Envelope: Decodable { var message: Work }
    private struct Person: Decodable {
        var given: String?
        var family: String?
        var name: String?
        var formatted: String {
            if let name { return name }
            return [family, given].compactMap { $0 }.joined(separator: ", ")
        }
    }
    private struct Institution: Decodable { var name: String? }
    private struct InstitutionWork: Decodable { var institution: [Institution]? }
    private struct InstitutionEnvelope: Decodable { var message: InstitutionWork }
    private struct Published: Decodable {
        var dateParts: [[Int]]
        enum CodingKeys: String, CodingKey { case dateParts = "date-parts" }
    }
    private struct Work: Decodable {
        var DOI: String?
        var type: String?
        var title: [String]?
        var author: [Person]?
        var editor: [Person]?
        var containerTitle: [String]?
        var volume: String?
        var issue: String?
        var page: String?
        var publisher: String?
        var ISBN: [String]?
        var ISSN: [String]?
        var URL: String?
        var abstract: String?
        var published: Published?
        enum CodingKeys: String, CodingKey {
            case DOI, type, title, author, editor, volume, issue, page, publisher, ISBN, ISSN, URL, abstract, published
            case containerTitle = "container-title"
        }
    }
}
