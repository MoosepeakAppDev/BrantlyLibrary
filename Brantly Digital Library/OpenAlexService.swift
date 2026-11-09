import Foundation

struct OpenAlexWork: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let authors: [String]
    let year: Int?
    let citationCount: Int
    let doi: String?
    let source: String?
    let isOpenAccess: Bool
    let landingPage: URL?
    let relatedWorkIDs: [String]
    let referencedWorkIDs: [String]
    let type: String?

    var openAlexURL: URL? { URL(string: id) }
    var workID: String { id.split(separator: "/").last.map(String.init) ?? id }

    func referenceRecord() -> Book {
        var book = ReferenceImporter.emptyRecord()
        book.title = title
        book.author = ReferenceImporter.normalizedNames(authors)
        book.publicationDateText = year.map(String.init)
        book.research.doi = doi.flatMap(CrossrefService.normalizedDOI) ?? ""
        book.research.container = source ?? ""
        book.research.url = landingPage?.absoluteString ?? openAlexURL?.absoluteString ?? ""
        book.research.kind = Self.referenceKind(type)
        return book
    }

    private static func referenceKind(_ type: String?) -> ReferenceKind {
        switch type {
        case "book": .book
        case "book-chapter": .chapter
        case "proceedings-article": .conference
        case "dissertation": .thesis
        case "report": .report
        case "preprint": .preprint
        default: .article
        }
    }
}

struct OpenAlexDiscovery: Sendable {
    let source: OpenAlexWork
    let similar: [OpenAlexWork]
    let citing: [OpenAlexWork]
    let references: [OpenAlexWork]
}

enum OpenAlexError: LocalizedError {
    case noMatch
    case service(String)

    var errorDescription: String? {
        switch self {
        case .noMatch: "No confident OpenAlex match was found for this item. Add a DOI or improve its title and author metadata."
        case .service(let message): message
        }
    }
}

struct OpenAlexService: Sendable {
    private struct Envelope: Decodable { let results: [Record] }
    private struct Record: Decodable {
        struct IDSet: Decodable { let doi: String?; let pmid: String? }
        struct Authorship: Decodable {
            struct Author: Decodable { let display_name: String }
            let author: Author
        }
        struct Location: Decodable {
            struct Source: Decodable { let display_name: String? }
            let landing_page_url: URL?
            let source: Source?
        }
        struct Access: Decodable { let is_oa: Bool? }
        let id: String
        let display_name: String?
        let publication_year: Int?
        let cited_by_count: Int?
        let doi: String?
        let ids: IDSet?
        let authorships: [Authorship]?
        let primary_location: Location?
        let open_access: Access?
        let related_works: [String]?
        let referenced_works: [String]?
        let type: String?

        var work: OpenAlexWork {
            OpenAlexWork(
                id: id, title: display_name ?? "Untitled", authors: authorships?.map(\.author.display_name) ?? [],
                year: publication_year, citationCount: cited_by_count ?? 0, doi: doi ?? ids?.doi,
                source: primary_location?.source?.display_name, isOpenAccess: open_access?.is_oa ?? false,
                landingPage: primary_location?.landing_page_url, relatedWorkIDs: related_works ?? [],
                referencedWorkIDs: referenced_works ?? [], type: type
            )
        }
    }

    private static let fields = "id,display_name,publication_year,cited_by_count,doi,ids,authorships,primary_location,open_access,related_works,referenced_works,type"

    func lookup(_ book: Book) async throws -> OpenAlexWork {
        if let doi = CrossrefService.normalizedDOI(book.research.doi),
           let work = try await first(filter: "doi:https://doi.org/\(doi)") {
            return work
        }
        if !book.research.pmid.isEmpty,
           let work = try await first(filter: "pmid:\(book.research.pmid)") {
            return work
        }
        let candidates = try await search([book.title, book.author].filter { !$0.isEmpty }.joined(separator: " "), count: 5)
        guard let match = Self.bestMatch(for: book, in: candidates) else { throw OpenAlexError.noMatch }
        return match
    }

    func discovery(for book: Book) async throws -> OpenAlexDiscovery {
        let source = try await lookup(book)
        async let similar = works(ids: Array(source.relatedWorkIDs.prefix(12)))
        async let citing = list(filter: "cites:\(source.workID)", search: nil, count: 12, sort: "cited_by_count:desc")
        async let references = works(ids: Array(source.referencedWorkIDs.prefix(12)))
        let query = ([book.title] + book.tags.prefix(5)).joined(separator: " ")
        async let titleMatches = search(query, count: 12)
        let groups = try await (similar, citing, references, titleMatches)
        let sourceID = source.id
        let combinedSimilar = Self.unique(groups.0 + groups.3).filter { $0.id != sourceID }
        return OpenAlexDiscovery(source: source, similar: combinedSimilar, citing: groups.1, references: groups.2)
    }

    private func first(filter: String) async throws -> OpenAlexWork? {
        try await list(filter: filter, search: nil, count: 1).first
    }

    private func works(ids: [String]) async throws -> [OpenAlexWork] {
        let workIDs = ids.map { $0.split(separator: "/").last.map(String.init) ?? $0 }
        guard !workIDs.isEmpty else { return [] }
        return try await list(filter: "openalex_id:\(workIDs.joined(separator: "|"))", search: nil, count: workIDs.count)
    }

    private func search(_ query: String, count: Int) async throws -> [OpenAlexWork] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return try await list(filter: nil, search: query, count: count, sort: "relevance_score:desc")
    }

    private func list(filter: String?, search: String?, count: Int, sort: String? = nil) async throws -> [OpenAlexWork] {
        var components = URLComponents(string: "https://api.openalex.org/works")
        var items = [URLQueryItem(name: "per_page", value: String(min(max(count, 1), 100))),
                     URLQueryItem(name: "select", value: Self.fields)]
        if let filter { items.append(URLQueryItem(name: "filter", value: filter)) }
        if let search { items.append(URLQueryItem(name: "search", value: search)) }
        if let sort { items.append(URLQueryItem(name: "sort", value: sort)) }
        components?.queryItems = items
        guard let url = components?.url else { throw OpenAlexError.service("The OpenAlex request could not be created.") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("BrantlyDigitalLibrary/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw OpenAlexError.service("OpenAlex returned an invalid response.") }
        guard (200..<300).contains(http.statusCode) else {
            let message = http.statusCode == 429
                ? "OpenAlex’s request limit was reached. Please try again later."
                : "OpenAlex could not complete this request (HTTP \(http.statusCode))."
            throw OpenAlexError.service(message)
        }
        return try JSONDecoder().decode(Envelope.self, from: data).results.map(\.work)
    }

    private static func bestMatch(for book: Book, in candidates: [OpenAlexWork]) -> OpenAlexWork? {
        let wantedTitle = normalized(book.title)
        let wantedAuthors = normalized(book.author)
        let ranked = candidates.map { candidate -> (OpenAlexWork, Int) in
            let title = normalized(candidate.title)
            var score = title == wantedTitle ? 100 : (title.contains(wantedTitle) || wantedTitle.contains(title) ? 60 : 0)
            if !wantedAuthors.isEmpty, candidate.authors.contains(where: { wantedAuthors.contains(normalized($0)) }) { score += 25 }
            return (candidate, score)
        }.sorted { $0.1 > $1.1 }
        guard let best = ranked.first, best.1 >= 60 else { return nil }
        return best.0
    }

    private static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .filter { $0.isLetter || $0.isNumber }
    }

    private static func unique(_ works: [OpenAlexWork]) -> [OpenAlexWork] {
        var ids: Set<String> = []
        return works.filter { ids.insert($0.id).inserted }
    }
}
