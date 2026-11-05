import Foundation

enum ReferenceKind: String, Codable, CaseIterable, Identifiable {
    case book = "Book", chapter = "Book chapter", article = "Journal article", thesis = "Dissertation", report = "Report"
    var id: Self { self }
    var ris: String {
        switch self {
        case .book: "BOOK"
        case .chapter: "CHAP"
        case .article: "JOUR"
        case .thesis: "THES"
        case .report: "RPRT"
        }
    }
}

enum ReadingStage: String, Codable, CaseIterable, Identifiable {
    case inbox = "Inbox", toRead = "To read", reading = "Reading", reviewed = "Reviewed", cited = "Cited"
    var id: Self { self }
}

struct ResearchMetadata: Codable, Hashable {
    var kind: ReferenceKind = .book
    var doi = ""
    var container = ""
    var volume = ""
    var issue = ""
    var pages = ""
    var edition = ""
    var editors = ""
    var projects: [String: ReadingStage] = [:]
    var question = ""
    var framework = ""
    var methods = ""
    var population = ""
    var findings = ""
    var limitations = ""
    var interpretation = ""
    var evidencePage = ""
    var notes = ""
    var issn = ""
    var url = ""
    /// University for dissertations; issuing institution for reports.
    var institution = ""
    /// For example "PhD dissertation" or "Master's thesis".
    var thesisType = ""
    var reportNumber = ""
}

extension ResearchMetadata {
    // Every key is optional so catalogs written before a field existed still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) throws -> String { try c.decodeIfPresent(String.self, forKey: key) ?? "" }
        kind = try c.decodeIfPresent(ReferenceKind.self, forKey: .kind) ?? .book
        projects = try c.decodeIfPresent([String: ReadingStage].self, forKey: .projects) ?? [:]
        doi = try text(.doi); container = try text(.container); volume = try text(.volume)
        issue = try text(.issue); pages = try text(.pages); edition = try text(.edition)
        editors = try text(.editors); question = try text(.question); framework = try text(.framework)
        methods = try text(.methods); population = try text(.population); findings = try text(.findings)
        limitations = try text(.limitations); interpretation = try text(.interpretation)
        evidencePage = try text(.evidencePage); notes = try text(.notes); issn = try text(.issn)
        url = try text(.url); institution = try text(.institution); thesisType = try text(.thesisType)
        reportNumber = try text(.reportNumber)
    }
}

/// A structured personal or organizational name. Names are persisted in the catalog's
/// existing "Family, Given; Family, Given" strings, which RIS and BibTeX also use.
struct PersonName: Hashable, Identifiable {
    var id = UUID()
    var family = ""
    var given = ""
    /// Organizations have no given name and must not be inverted or abbreviated.
    var isOrganization: Bool { given.isEmpty }

    static func parse(_ list: String) -> [PersonName] {
        list.split(separator: ";").compactMap { part in
            let text = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            if let comma = text.firstIndex(of: ",") {
                return PersonName(family: text[..<comma].trimmingCharacters(in: .whitespaces),
                                  given: text[text.index(after: comma)...].trimmingCharacters(in: .whitespaces))
            }
            return PersonName(family: text)
        }
    }

    static func format(_ names: [PersonName]) -> String {
        names.map(\.inverted).filter { !$0.isEmpty }.joined(separator: "; ")
    }

    var inverted: String {
        let family = family.trimmingCharacters(in: .whitespaces)
        let given = given.trimmingCharacters(in: .whitespaces)
        return given.isEmpty ? family : family + ", " + given
    }
}

/// Describes what a collection represents. Membership itself stays on each book
/// (`ResearchMetadata.projects`), so one file can sit on many shelves.
enum CollectionKind: String, Codable, CaseIterable, Identifiable {
    case project = "Research project", chapter = "Manuscript chapter", course = "Course", topic = "Topic"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .project: "folder"
        case .chapter: "doc.text"
        case .course: "graduationcap"
        case .topic: "tag"
        }
    }
}

struct CollectionInfo: Codable, Hashable {
    var kind: CollectionKind = .project
    var summary = ""
}

/// A passage saved to a collection's notebook, with a link back to its file and page.
struct NotebookEntry: Identifiable, Codable, Hashable {
    var id = UUID()
    /// The file the passage came from, which may be an alternate version of `primaryID`.
    var bookID: UUID
    var primaryID: UUID
    var page: Int?
    var pageLabel: String
    var source: PassageSource
    var quote: String
    /// The annotation's own comment and tags, or the research-note field name.
    var comment: String
    /// Your commentary on the passage, written in the notebook.
    var thoughts = ""
    var added = Date()

    init(_ passage: ResearchPassage) {
        bookID = passage.bookID
        primaryID = passage.primaryID
        page = passage.page
        pageLabel = passage.pageLabel
        source = passage.source
        quote = passage.quote
        comment = passage.comment
    }

    /// Identifies the same passage gathered twice.
    var signature: String { "\(bookID)|\(page ?? -1)|\(quote)|\(comment)" }
}

struct ResearchSmartCollection: Identifiable, Codable {
    var id = UUID()
    var name: String
    var query: String
    var project: String
    var filter: String
    /// Optional so collections saved before rules existed still load.
    var rules: SmartRuleSet?
}
