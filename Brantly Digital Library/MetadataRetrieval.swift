import Foundation
import PDFKit

/// A persistent identifier that can be resolved to citation metadata.
enum ReferenceIdentifier: Hashable, CustomStringConvertible {
    case doi(String), isbn(String), pmid(String), arxiv(String)

    var description: String {
        switch self {
        case .doi(let value): "DOI \(value)"
        case .isbn(let value): "ISBN \(value)"
        case .pmid(let value): "PMID \(value)"
        case .arxiv(let value): "arXiv \(value)"
        }
    }

    /// Finds identifiers in pasted text: one per line or separated by spaces/commas.
    /// Accepts bare values, prefixes ("doi:", "PMID:", "arXiv:") and resolver URLs.
    static func detect(in text: String) -> [ReferenceIdentifier] {
        var found: [ReferenceIdentifier] = []
        // Lines first, so "PMID: 123" and "arXiv: 1706.03762" keep their prefixes.
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if let identifier = parse(trimmed) {
                found.append(identifier)
            } else {
                found += trimmed.split(whereSeparator: { $0 == " " || $0 == "," || $0 == ";" || $0 == "\t" })
                    .compactMap { parse(String($0)) }
            }
        }
        var seen = Set<ReferenceIdentifier>()
        return found.filter { seen.insert($0).inserted }
    }

    static func parse(_ raw: String) -> ReferenceIdentifier? {
        let text = raw.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".,;")))
        let lower = text.lowercased()
        if lower.hasPrefix("pmid") {
            let digits = text.drop { !$0.isNumber }
            return digits.allSatisfy(\.isNumber) && (1...9).contains(digits.count) ? .pmid(String(digits)) : nil
        }
        if lower.contains("pubmed.ncbi.nlm.nih.gov/"), let match = text.range(of: #"\d{1,9}"#, options: .regularExpression) {
            return .pmid(String(text[match]))
        }
        if let arxiv = arxivID(in: text, requireContext: false) { return .arxiv(arxiv) }
        if let range = text.range(of: #"10\.\d{4,9}/\S+"#, options: .regularExpression),
           let doi = CrossrefService.normalizedDOI(String(text[range])) {
            return .doi(doi)
        }
        if let isbn = BookMetadataService.normalizedISBN(text) { return .isbn(isbn) }
        // Bare numbers that are not ISBNs are read as PubMed IDs.
        if text.allSatisfy(\.isNumber), (1...9).contains(text.count) { return .pmid(text) }
        return nil
    }

    /// New-style (1706.03762v7) and old-style (hep-th/9901001) arXiv IDs. In free text such as
    /// a PDF page, require an "arXiv" prefix so ordinary numbers are not mistaken for IDs.
    static func arxivID(in text: String, requireContext: Bool) -> String? {
        let prefixed = #"(?i)(?:arxiv:\s*|arxiv\.org/(?:abs|pdf)/)(\d{4}\.\d{4,5}(?:v\d+)?|[a-z\-]+(?:\.[A-Z]{2})?/\d{7}(?:v\d+)?)"#
        if let range = text.range(of: prefixed, options: .regularExpression) {
            let match = String(text[range])
            return match.replacingOccurrences(of: #"(?i)^(arxiv:\s*|arxiv\.org/(abs|pdf)/)"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: ".pdf", with: "")
        }
        guard !requireContext else { return nil }
        if text.range(of: #"^\d{4}\.\d{4,5}(v\d+)?$"#, options: .regularExpression) != nil { return text }
        if text.range(of: #"^[a-z\-]+(\.[A-Z]{2})?/\d{7}(v\d+)?$"#, options: .regularExpression) != nil { return text }
        return nil
    }
}

enum MetadataRetrieval {
    enum RetrievalError: LocalizedError {
        case notFound(String), unavailable(String)
        var errorDescription: String? {
            switch self {
            case .notFound(let what): "No record was found for \(what)."
            case .unavailable(let service): "\(service) could not be reached. Check your connection and try again."
            }
        }
    }

    /// Looks up one identifier. Only the identifier is sent to the corresponding service.
    static func lookup(_ identifier: ReferenceIdentifier) async throws -> Book {
        var book = ReferenceImporter.emptyRecord()
        switch identifier {
        case .doi(let doi):
            book.research.doi = doi
            book.research.kind = .article
            return try await CrossrefService.lookup(book)
        case .isbn(let isbn):
            let metadata = try await OpenLibraryService().fetchMetadata(isbn: isbn)
            book = metadata.applying(to: book, applyCategorySuggestion: true)
            book.research.kind = .book
            book.research.metadataSource = "Library of Congress / Open Library"
            return book
        case .pmid(let pmid):
            return try await pubMed(pmid)
        case .arxiv(let id):
            return try await arXiv(id)
        }
    }

    // MARK: PubMed

    private struct PubMedEnvelope: Decodable {
        struct Result: Decodable {
            let uids: [String]
            let records: [String: Summary]
            private struct Key: CodingKey {
                var stringValue: String; var intValue: Int? { nil }
                init(stringValue: String) { self.stringValue = stringValue }
                init?(intValue: Int) { nil }
            }
            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: Key.self)
                uids = try container.decode([String].self, forKey: Key(stringValue: "uids"))
                var records: [String: Summary] = [:]
                for uid in uids { records[uid] = try? container.decode(Summary.self, forKey: Key(stringValue: uid)) }
                self.records = records
            }
        }
        struct Summary: Decodable {
            struct Author: Decodable { let name: String; let authtype: String? }
            struct ArticleID: Decodable { let idtype: String; let value: String }
            let title: String?
            let authors: [Author]?
            let fulljournalname: String?
            let source: String?
            let pubdate: String?
            let volume: String?
            let issue: String?
            let pages: String?
            let articleids: [ArticleID]?
            let pubtype: [String]?
        }
        let result: Result
    }

    static func pubMed(_ pmid: String) async throws -> Book {
        var components = URLComponents(string: "https://eutils.ncbi.nlm.nih.gov/entrez/eutils/esummary.fcgi")
        components?.queryItems = [URLQueryItem(name: "db", value: "pubmed"), URLQueryItem(name: "id", value: pmid),
                                  URLQueryItem(name: "retmode", value: "json")]
        guard let url = components?.url else { throw RetrievalError.notFound("PMID \(pmid)") }
        let data = try await fetch(url, service: "PubMed")
        guard let summary = try JSONDecoder().decode(PubMedEnvelope.self, from: data).result.records[pmid],
              let title = summary.title, !title.isEmpty else { throw RetrievalError.notFound("PMID \(pmid)") }
        return pubMedRecord(summary, pmid: pmid)
    }

    private static func pubMedRecord(_ summary: PubMedEnvelope.Summary, pmid: String) -> Book {
        var book = ReferenceImporter.emptyRecord()
        book.research.kind = .article
        book.research.pmid = pmid
        book.research.metadataSource = "PubMed"
        book.title = (summary.title ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        book.author = PersonName.format((summary.authors ?? []).filter { ($0.authtype ?? "Author") == "Author" }
            .flatMap { PersonName.parse(ReferenceImporter.normalizedName($0.name)) })
        book.research.container = summary.fulljournalname ?? summary.source ?? ""
        book.publicationDateText = pubMedDate(summary.pubdate ?? "")
        book.research.volume = summary.volume ?? ""
        book.research.issue = summary.issue ?? ""
        book.research.pages = expandPageRange(summary.pages ?? "")
        if let doi = summary.articleids?.first(where: { $0.idtype == "doi" })?.value {
            book.research.doi = CrossrefService.normalizedDOI(doi) ?? doi
        }
        book.research.url = "https://pubmed.ncbi.nlm.nih.gov/\(pmid)/"
        return book
    }

    /// "1998 Feb 28" → "1998-02-28"; "2021 Mar" → "2021-03".
    static func pubMedDate(_ text: String) -> String {
        let parts = text.split(separator: " ")
        guard let year = parts.first, year.count == 4 else { return text }
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        guard parts.count > 1, let month = months.firstIndex(of: String(parts[1].prefix(3)).lowercased()) else { return String(year) }
        var result = "\(year)-" + String(format: "%02d", month + 1)
        if parts.count > 2, let day = Int(parts[2]) { result += String(format: "-%02d", day) }
        return result
    }

    /// PubMed abbreviates ranges ("637-41"); citation styles expect "637–641".
    static func expandPageRange(_ text: String) -> String {
        let parts = text.split(separator: "-", maxSplits: 1).map(String.init)
        guard parts.count == 2, let start = Int(parts[0]), Int(parts[1]) != nil, parts[1].count < parts[0].count else {
            return text.replacingOccurrences(of: "-", with: "–")
        }
        let end = String(parts[0].dropLast(parts[1].count)) + parts[1]
        return Int(end).map { $0 >= start ? "\(start)–\(end)" : text } ?? text
    }

    // MARK: arXiv

    static func arXiv(_ id: String) async throws -> Book {
        var components = URLComponents(string: "https://export.arxiv.org/api/query")
        components?.queryItems = [URLQueryItem(name: "id_list", value: id)]
        guard let url = components?.url else { throw RetrievalError.notFound("arXiv \(id)") }
        let data = try await fetch(url, service: "arXiv")
        guard var book = ArxivFeedParser.parse(data) else { throw RetrievalError.notFound("arXiv \(id)") }
        book.research.arxivID = id.replacingOccurrences(of: #"v\d+$"#, with: "", options: .regularExpression)
        book.research.metadataSource = "arXiv"
        book.research.url = "https://arxiv.org/abs/\(book.research.arxivID)"
        return book
    }

    private static func fetch(_ url: URL, service: String) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue("BrantlyDigitalLibrary/1.0", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let response = response as? HTTPURLResponse, response.statusCode == 200 else { throw RetrievalError.unavailable(service) }
            return data
        } catch let error as RetrievalError { throw error }
        catch { throw RetrievalError.unavailable(service) }
    }

    // MARK: Filling records

    /// The identifier stored on a record, or one found in its PDF's first pages.
    static func identifier(for book: Book) -> ReferenceIdentifier? {
        if let doi = CrossrefService.normalizedDOI(book.research.doi) { return .doi(doi) }
        if !book.research.pmid.isEmpty { return .pmid(book.research.pmid) }
        if !book.research.arxivID.isEmpty { return .arxiv(book.research.arxivID) }
        if book.hasFile, book.format == .pdf {
            if let doi = CrossrefService.detectDOI(in: book) { return .doi(doi) }
            if let pdf = PDFDocument(url: URL(fileURLWithPath: book.filePath)),
               let text = pdf.page(at: 0)?.string, let arxiv = ReferenceIdentifier.arxivID(in: text, requireContext: true) {
                return .arxiv(arxiv)
            }
        }
        if let isbn = BookMetadataService.normalizedISBN(book.isbn ?? "") { return .isbn(isbn) }
        return nil
    }

    /// Merges online metadata into a record without overwriting anything the user entered.
    /// Placeholder values from import (file-name titles, "Unknown author", the default Book type)
    /// count as empty.
    static func fill(_ book: Book, from online: Book) -> Book {
        var result = book
        let fileStem = book.hasFile ? URL(fileURLWithPath: book.filePath).deletingPathExtension().lastPathComponent : ""
        let placeholderTitle = book.title.isEmpty || book.title == "Untitled" || book.title == fileStem
            || book.title.range(of: #"^\d+$|^[0-9A-F-]{36}$|\.(pdf|docx?)$"#, options: [.regularExpression, .caseInsensitive]) != nil
        if placeholderTitle, !online.title.isEmpty { result.title = online.title }
        if book.author.isEmpty || book.author.localizedCaseInsensitiveCompare("Unknown author") == .orderedSame, !online.author.isEmpty {
            result.author = online.author
        }
        if book.research.kind == .book, online.research.kind != .book { result.research.kind = online.research.kind }
        for path in [\Book.publisher, \.isbn, \.publicationDateText, \.publicationPlace, \.description] {
            if result[keyPath: path]?.isEmpty ?? true, let value = online[keyPath: path], !value.isEmpty { result[keyPath: path] = value }
        }
        if result.coverData == nil { result.coverData = online.coverData }
        for path in [\ResearchMetadata.doi, \.container, \.volume, \.issue, \.pages, \.edition, \.editors, \.issn, \.url,
                     \.institution, \.thesisType, \.reportNumber, \.pmid, \.arxivID, \.metadataSource] {
            if result.research[keyPath: path].isEmpty { result.research[keyPath: path] = online.research[keyPath: path] }
        }
        return result
    }

    /// Finds an identifier for the record and fills its gaps from the matching service.
    static func retrieve(for book: Book) async throws -> Book {
        guard let identifier = identifier(for: book) else {
            throw RetrievalError.notFound("“\(book.title)” (no DOI, PMID, arXiv ID or ISBN in the record or its first pages)")
        }
        var online = try await lookup(identifier)
        // ISBN catalog records often omit publication place and contributor roles. Supplement
        // those fields from the attached edition's title/copyright pages when available.
        if case .isbn = identifier, book.hasFile,
           let local = try? await BookMetadataService.extract(
               url: URL(fileURLWithPath: book.filePath),
               format: book.format
           ) {
            if online.publicationPlace?.isEmpty ?? true {
                online.publicationPlace = local.publicationPlace
            }
            if online.research.editors.isEmpty, let editors = local.editors {
                online.research.editors = editors
                let editorKeys = Set(PersonName.parse(editors).map { $0.inverted.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) })
                let remainingAuthors = PersonName.parse(online.author).filter {
                    !editorKeys.contains($0.inverted.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current))
                }
                online.author = PersonName.format(remainingAuthors)
            }
        }
        // PubMed and arXiv records that also have a DOI get Crossref's fuller publication data.
        if case .doi = identifier {} else if CrossrefService.normalizedDOI(online.research.doi) != nil,
           let crossref = try? await CrossrefService.lookup(online) {
            online = crossref
        }
        return BookCategorySuggester.applySuggestions(to: fill(book, from: online))
    }
}

/// Reads the first entry of an arXiv Atom feed.
private final class ArxivFeedParser: NSObject, XMLParserDelegate {
    private var book = ReferenceImporter.emptyRecord()
    private var inEntry = false
    private var found = false
    private var text = ""
    private var authors: [String] = []

    static func parse(_ data: Data) -> Book? {
        let delegate = ArxivFeedParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        parser.parse()
        return delegate.found ? delegate.book : nil
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        text = ""
        if name == "entry" { inEntry = !found }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard inEntry else { return }
        let value = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        switch name {
        case "title": book.title = value
        case "summary": book.description = value
        case "name": authors.append(ReferenceImporter.normalizedName(value))
        case "published": book.publicationDateText = String(value.prefix(10))
        case "doi": book.research.doi = CrossrefService.normalizedDOI(value) ?? value
        case "journal_ref": book.research.notes = "Published as: " + value
        case "entry":
            inEntry = false
            // The API answers unknown IDs with an "Error" entry.
            found = !book.title.isEmpty && book.title != "Error"
            book.author = PersonName.format(authors.flatMap { PersonName.parse($0) })
            book.research.kind = .preprint
            book.research.container = "arXiv"
        default: break
        }
        text = ""
    }
}
