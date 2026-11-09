import Foundation

/// A library record as CSL-JSON, the input format of the citation processor.
nonisolated struct CSLItem: Encodable, Sendable {
    nonisolated struct Name: Encodable, Sendable {
        var family: String
        var given: String?
        var literal: String?
    }

    nonisolated struct DateParts: Encodable, Sendable {
        var dateParts: [[Int]]
        enum CodingKeys: String, CodingKey { case dateParts = "date-parts" }
    }

    var id: String
    var type: String
    var title: String
    var author: [Name]?
    var editor: [Name]?
    var issued: DateParts?
    var accessed: DateParts?
    var containerTitle: String?
    var collectionTitle: String?
    var volume: String?
    var issue: String?
    var page: String?
    var edition: String?
    var publisher: String?
    var publisherPlace: String?
    var DOI: String?
    var URL: String?
    var ISBN: String?
    var ISSN: String?
    var number: String?
    var genre: String?

    enum CodingKeys: String, CodingKey {
        case id, type, title, author, editor, issued, accessed, volume, issue, page, edition, publisher
        case containerTitle = "container-title"
        case collectionTitle = "collection-title"
        case publisherPlace = "publisher-place"
        case DOI, URL, ISBN, ISSN, number, genre
    }

    @MainActor
    init(_ book: Book) {
        id = book.id.uuidString
        type = Self.cslType(book.research.kind)
        title = book.title
        author = Self.names(book.author)
        editor = Self.names(book.research.editors)
        issued = Self.date(book.publicationDateText, fallback: book.publicationDate)
        accessed = Self.date(book.research.accessed)
        containerTitle = Self.nonempty(book.research.container)
        collectionTitle = Self.nonempty(book.series)
        volume = Self.nonempty(book.research.volume)
        issue = Self.nonempty(book.research.issue)
        page = Self.nonempty(book.research.pages)
        edition = Self.nonempty(book.research.edition)
        publisher = Self.nonempty(book.publisher)
        publisherPlace = Self.nonempty(book.publicationPlace)
        DOI = Self.nonempty(book.research.doi)
        URL = Self.nonempty(book.research.url)
        ISBN = Self.nonempty(book.isbn)
        ISSN = Self.nonempty(book.research.issn)
        number = Self.nonempty(book.research.reportNumber)
        genre = Self.nonempty(book.research.thesisType)
        if publisher == nil, [.thesis, .report].contains(book.research.kind) {
            publisher = Self.nonempty(book.research.institution)
        }
    }

    @MainActor
    private static func names(_ value: String) -> [Name]? {
        let names = PersonName.parse(value).map { name in
            Name(
                family: name.isOrganization ? "" : name.family,
                given: name.isOrganization ? nil : name.given,
                literal: name.isOrganization ? name.family : nil
            )
        }
        return names.isEmpty ? nil : names
    }

    private static func nonempty(_ value: String?) -> String? {
        let cleaned = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func date(_ value: String?, fallback: Date? = nil) -> DateParts? {
        let numbers = (value ?? "").split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        if let year = numbers.first, (1000...9999).contains(year) {
            return DateParts(dateParts: [Array(numbers.prefix(3))])
        }
        guard let fallback else { return nil }
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: fallback)
        guard let year = parts.year else { return nil }
        return DateParts(dateParts: [[year, parts.month ?? 1, parts.day ?? 1]])
    }

    @MainActor
    private static func cslType(_ kind: ReferenceKind) -> String {
        switch kind {
        case .book: "book"
        case .chapter: "chapter"
        case .article: "article-journal"
        case .thesis: "thesis"
        case .report: "report"
        case .conference: "paper-conference"
        case .preprint: "article"
        case .webpage: "webpage"
        case .newspaper: "article-newspaper"
        case .magazine: "article-magazine"
        }
    }
}
