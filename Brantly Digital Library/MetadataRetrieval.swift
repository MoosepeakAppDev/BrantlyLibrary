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
        if hasPlaceholderTitle(book), !online.title.isEmpty, !isPlaceholderTitle(online.title) { result.title = online.title }
        if isUnknownAuthor(book.author), !isUnknownAuthor(online.author) {
            result.author = online.author
        }
        if book.research.kind == .book, online.research.kind != .book { result.research.kind = online.research.kind }
        for path in [\Book.publisher, \.isbn, \.publicationDateText, \.publicationPlace, \.description] {
            if result[keyPath: path]?.isEmpty ?? true, let value = online[keyPath: path], !value.isEmpty { result[keyPath: path] = value }
        }
        if !result.hasCover { result.coverData = online.coverData }
        for path in [\ResearchMetadata.doi, \.container, \.volume, \.issue, \.pages, \.edition, \.editors, \.issn, \.url,
                     \.institution, \.thesisType, \.reportNumber, \.pmid, \.arxivID, \.metadataSource] {
            if result.research[keyPath: path].isEmpty { result.research[keyPath: path] = online.research[keyPath: path] }
        }
        return result
    }

    // MARK: Missing titles and authors

    /// Whether a title is a stand-in left by import rather than a real title: a file name, a bare
    /// number or date, a name a scanner or word processor gave the file, or a working-file name
    /// such as "07 qxp" or "Global AI FORMATTED v2".
    static func isPlaceholderTitle(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if isCertainPlaceholderTitle(trimmed) { return true }
        if fourDigitTitle(trimmed) { return false }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        return workingFilePattern.firstMatch(in: trimmed, range: range) != nil
            || draftMarkerPattern.firstMatch(in: trimmed, range: range) != nil
    }

    /// Titles no document can make real: empty, file names, numbers and dates alone, and names
    /// scanners and word processors give files. Other placeholder signs only cast doubt, which
    /// the document's own text can settle.
    static func isCertainPlaceholderTitle(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        if fourDigitTitle(trimmed) { return false }
        if TitleAnalysis.looksLikeFileName(trimmed) || !trimmed.contains(where: \.isLetter) { return true }
        return generatedNamePattern.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil
    }

    /// Four digits may be a real title, such as "1984"; other bare numbers are file names.
    private static func fourDigitTitle(_ title: String) -> Bool {
        title.count == 4 && title.allSatisfy { $0.isASCII && $0.isNumber }
    }

    // Compiled once: the library sidebar checks every record's title.
    private static let generatedNamePattern = try! NSRegularExpression(
        pattern: #"\.(pdf|docx?|pptx?)\b|^(untitled|document\d*|scan\d*|microsoft word\b.*|ecopy, inc\.?)$"#,
        options: .caseInsensitive
    )
    /// Layout files, page ranges, and version numbers.
    private static let workingFilePattern = try! NSRegularExpression(pattern: #"\b(indd|qxp)\b|\bpp\d+|\bv\d+\b"#, options: .caseInsensitive)
    /// Working-file words typed in capitals, such as "FORMATTED" or "pp122-136FIX".
    private static let draftMarkerPattern = try! NSRegularExpression(pattern: #"(FIX|FINAL|FORMATTED|CORRECTED|DRAFT)\b"#)

    /// Also treats a title copied from the record's own file name as a placeholder.
    static func hasPlaceholderTitle(_ book: Book) -> Bool {
        if isPlaceholderTitle(book.title) { return true }
        guard book.hasFile else { return false }
        let fileStem = ((book.filePath as NSString).lastPathComponent as NSString).deletingPathExtension
        return book.title == fileStem
    }

    /// Word processors and PDF tools often record the program or account as the author.
    private static let unknownAuthors: Set<String> = ["unknown", "unknown author", "anonymous", "microsoft word", "administrator", "admin", "user", "owner"]

    /// Also treats as unknown what cannot be a person's or organization's name: very short
    /// values, values with digits ("GMC1", "23"), and single lowercase words ("wadwap").
    static func isUnknownAuthor(_ author: String) -> Bool {
        let trimmed = author.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= 2 || trimmed.contains(where: \.isNumber) { return true }
        if !trimmed.contains(" "), !trimmed.contains(","), trimmed == trimmed.lowercased() { return true }
        return trimmed.count <= 14 && unknownAuthors.contains(trimmed.lowercased())
    }

    /// Whether the record's title or author is missing or looks like a placeholder. This only
    /// reads the record; `findTitleAndAuthor` also checks real-looking values against the file.
    static func needsTitleOrAuthor(_ book: Book) -> Bool {
        isUnknownAuthor(book.author) || hasPlaceholderTitle(book)
    }

    /// An ISBN in a title such as "0521851289.Cambridge.University.Press…" or "9780199202690",
    /// which bulk downloads often use as file names. Only numbers with a valid check digit count.
    static func isbn(inTitle title: String) -> String? {
        let pattern = #"(?<![0-9])(97[89][0-9]{10}|[0-9]{9}[0-9Xx])(?![0-9])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        return regex.matches(in: title, range: NSRange(title.startIndex..., in: title)).lazy.compactMap { match in
            Range(match.range(at: 1), in: title).flatMap { BookMetadataService.normalizedISBN(String(title[$0])) }
        }.first
    }

    /// Checks a record's title and author against what its file actually shows, and replaces
    /// any that are placeholders or that the file does not bear out, such as a working file name
    /// ("07 qxp") or the account that saved the file. Sources, in turn: the record's identifiers
    /// or one printed on the PDF's first pages, an ISBN used as the title, the heading of the
    /// first page confirmed by OpenAlex, a strict catalog title search, the details stored in the
    /// file, and finally the first page's heading and byline themselves.
    ///
    /// Anything taken from a catalog must also appear in the document when the document can be
    /// read, so a wrong DOI or search result cannot replace one bad value with another.
    /// - Throws: `RetrievalError.notFound` when nothing better was found.
    static func findTitleAndAuthor(for book: Book) async throws -> Book {
        let evidence: DocumentEvidence? = book.hasFile && book.format == .pdf
            ? await Task.detached(priority: .utility) { BookMetadataService.evidence(at: URL(fileURLWithPath: book.filePath)) }.value
            : nil
        var titleSettled = isTitleConfirmed(book.title, by: evidence)
        var authorSettled = isAuthorConfirmed(book.author, by: evidence)
        guard !titleSettled || !authorSettled else { return book }

        var result = book
        /// Takes the unsettled title and author from a candidate the document bears out, then
        /// fills other empty fields from it.
        func take(_ candidate: Book) {
            let titleFits = isTitleConfirmed(candidate.title, by: evidence)
            // A candidate whose title the document contradicts describes some other work.
            guard titleFits || (titleSettled && evidence == nil) else { return }
            if !titleSettled, titleFits {
                result.title = candidate.title
                titleSettled = true
            }
            if !authorSettled, isAuthorConfirmed(candidate.author, by: evidence) {
                result.author = candidate.author
                authorSettled = true
            }
            fillOtherFields(from: candidate)
        }
        /// Fills empty fields other than the title and author, which only pass the checks above.
        func fillOtherFields(from candidate: Book) {
            let (title, author) = (result.title, result.author)
            result = fill(result, from: candidate)
            result.title = title
            result.author = author
        }
        var done: Bool { titleSettled && authorSettled }

        // 1. An identifier in the record or on the PDF's first pages.
        if let identifier = identifier(for: result), let online = try? await lookup(identifier) { take(online) }

        // 2. An ISBN used as, or in, the title.
        if !done, let isbn = isbn(inTitle: book.title), let online = try? await lookup(.isbn(isbn)) { take(online) }

        // 3. The first page's heading, confirmed by a scholarly catalog.
        if !done, !titleSettled, let heading = evidence?.heading, isPlausibleHeading(heading),
           let work = await confirmedWork(titled: heading) {
            take(work.referenceRecord())
        }

        // 4. With the title settled, a strict catalog search for its author: scholarly works
        //    first, then books.
        if !done, titleSettled {
            let parsed = TitleAnalysis.parse(result.title)
            if let work = await confirmedWork(titled: parsed.title) { take(work.referenceRecord()) }
            if !authorSettled, let match = await BookMatcher.bestSearchMatch(title: parsed.title, author: parsed.author) {
                var candidate = ReferenceImporter.emptyRecord()
                candidate.title = result.title
                candidate.author = match.author
                take(candidate)
            }
        }

        // 5. The details stored in the file, used only where the document bears them out.
        if !done, result.hasFile, [.pdf, .epub, .kepub].contains(result.format),
           let extracted = try? await BookMetadataService.extract(url: URL(fileURLWithPath: result.filePath), format: result.format) {
            var candidate = ReferenceImporter.emptyRecord()
            candidate.title = extracted.title ?? ""
            candidate.author = extracted.author ?? ""
            candidate.isbn = extracted.isbn
            candidate.publisher = extracted.publisher
            if !titleSettled, isTitleConfirmed(candidate.title, by: evidence) {
                result.title = candidate.title
                titleSettled = true
            }
            if !authorSettled, isAuthorConfirmed(candidate.author, by: evidence) {
                result.author = candidate.author
                authorSettled = true
            }
            fillOtherFields(from: candidate)
        }

        // 6. The first page itself: its heading as the title and the names below it as the
        //    authors, when no catalog knows the work.
        if !titleSettled, let heading = evidence?.heading, isPlausibleHeading(heading) {
            result.title = heading
            titleSettled = true
        }
        if !authorSettled, let byline = evidence?.byline {
            result.author = byline
            authorSettled = true
        }

        guard result != book else {
            throw RetrievalError.notFound("a title or author for “\(book.title)”")
        }
        return BookCategorySuggester.applySuggestions(to: result)
    }

    /// A title the document shows; without a readable document, any title that looks real.
    static func isTitleConfirmed(_ title: String, by evidence: DocumentEvidence?) -> Bool {
        guard !isCertainPlaceholderTitle(title) else { return false }
        guard let evidence else { return !isPlaceholderTitle(title) }
        return evidence.confirms(title: title)
    }

    /// An author the document names; without a readable document, any author that looks real.
    static func isAuthorConfirmed(_ author: String, by evidence: DocumentEvidence?) -> Bool {
        let trimmed = author.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 2, !unknownAuthors.contains(trimmed.lowercased()) else { return false }
        guard let evidence else { return !isUnknownAuthor(author) }
        return evidence.confirms(author: author)
    }

    /// Whether a first-page heading reads as a title rather than a journal name or section label.
    static func isPlausibleHeading(_ heading: String) -> Bool {
        let words = heading.split(separator: " ")
        guard (3...30).contains(words.count), !isPlaceholderTitle(heading) else { return false }
        // Section labels, and journal names printed above an article's title.
        let label = #"(?i)^(abstract|contents|table of contents|introduction|preface|acknowledg(e)?ments|chapter \d+|references|index)\b"#
        let journal = #"(?i)^(the )?(international )?(journal|annals|proceedings|transactions|bulletin|review) of\b|\b(journal|quarterly|newsletter|magazine)$|\bvol\.|\bissn\b"#
        return heading.range(of: label, options: .regularExpression) == nil
            && heading.range(of: journal, options: .regularExpression) == nil
    }

    /// The OpenAlex work whose title nearly matches, or nil. Matching is strict, since a loose
    /// match would give a record someone else's author.
    private static func confirmedWork(titled title: String) async -> OpenAlexWork? {
        var query = ReferenceImporter.emptyRecord()
        query.title = title
        guard title.split(separator: " ").count >= 2,
              let work = try? await OpenAlexService().lookup(query),
              TitleAnalysis.similarity(title, work.title) >= 0.85 else { return nil }
        return work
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
