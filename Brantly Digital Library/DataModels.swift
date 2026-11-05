import Foundation

enum BookCategory: String, CaseIterable, Identifiable, Codable {
    case fiction = "Fiction"
    case nonFiction = "Non-Fiction"
    case academic = "Academic"
    case reference = "Reference"
    
    var id: String { rawValue }
}

struct Book: Identifiable, Hashable, Codable {
    var id = UUID()
    var title: String
    var author: String
    var format: BookFormat
    var filePath: String
    var fileSize: Int64
    var addedDate: Date
    var lastOpenDate: Date?
    var rating: Int? = 0
    var tags: [String] = []
    var category: BookCategory = .fiction
    var series: String?
    var seriesIndex: Int?
    var isbn: String?
    var publisher: String?
    var publicationDate: Date?
    var description: String?
    var publicationDateText: String?
    var publicationPlace: String?
    var copyrightYear: String?
    var coverData: Data?
    var research = ResearchMetadata()
    var alternateDocuments: [AlternateDocument] = []
    
    init(
        title: String,
        author: String,
        format: BookFormat,
        filePath: String,
        fileSize: Int64,
        addedDate: Date,
        lastOpenDate: Date? = nil,
        rating: Int? = 0,
        tags: [String] = [],
        category: BookCategory = .fiction,
        series: String? = nil,
        seriesIndex: Int? = nil,
        isbn: String? = nil,
        publisher: String? = nil,
        publicationDate: Date? = nil,
        description: String? = nil
    ) {
        self.id = UUID()
        self.title = title
        self.author = author
        self.format = format
        self.filePath = filePath
        self.fileSize = fileSize
        self.addedDate = addedDate
        self.lastOpenDate = lastOpenDate
        self.rating = rating
        self.tags = tags
        self.category = category
        self.series = series
        self.seriesIndex = seriesIndex
        self.isbn = isbn
        self.publisher = publisher
        self.publicationDate = publicationDate
        self.description = description
    }
    
    enum CodingKeys: String, CodingKey {
        case alternateDocuments, research, id, title, author, format, filePath, fileSize, addedDate, lastOpenDate, rating, tags, category, series, seriesIndex, isbn, publisher, publicationDate, description, publicationDateText, coverData, publicationPlace, copyrightYear
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        author = try container.decode(String.self, forKey: .author)
        format = try container.decode(BookFormat.self, forKey: .format)
        filePath = try container.decode(String.self, forKey: .filePath)
        fileSize = try container.decode(Int64.self, forKey: .fileSize)
        addedDate = try container.decode(Date.self, forKey: .addedDate)
        lastOpenDate = try container.decodeIfPresent(Date.self, forKey: .lastOpenDate)
        rating = try container.decodeIfPresent(Int.self, forKey: .rating)
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        category = try container.decode(BookCategory.self, forKey: .category)
        series = try container.decodeIfPresent(String.self, forKey: .series)
        seriesIndex = try container.decodeIfPresent(Int.self, forKey: .seriesIndex)
        isbn = try container.decodeIfPresent(String.self, forKey: .isbn)
        publisher = try container.decodeIfPresent(String.self, forKey: .publisher)
        publicationDate = try container.decodeIfPresent(Date.self, forKey: .publicationDate)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        publicationDateText = try container.decodeIfPresent(String.self, forKey: .publicationDateText)
        publicationPlace = try container.decodeIfPresent(String.self, forKey: .publicationPlace)
        copyrightYear = try container.decodeIfPresent(String.self, forKey: .copyrightYear)
        coverData = try container.decodeIfPresent(Data.self, forKey: .coverData)
        research = try container.decodeIfPresent(ResearchMetadata.self, forKey: .research) ?? ResearchMetadata()
        alternateDocuments = try container.decodeIfPresent([AlternateDocument].self, forKey: .alternateDocuments) ?? []
    }
    
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(author, forKey: .author)
        try container.encode(format, forKey: .format)
        try container.encode(filePath, forKey: .filePath)
        try container.encode(fileSize, forKey: .fileSize)
        try container.encode(addedDate, forKey: .addedDate)
        try container.encodeIfPresent(lastOpenDate, forKey: .lastOpenDate)
        try container.encodeIfPresent(rating, forKey: .rating)
        try container.encode(tags, forKey: .tags)
        try container.encode(category, forKey: .category)
        try container.encodeIfPresent(series, forKey: .series)
        try container.encodeIfPresent(seriesIndex, forKey: .seriesIndex)
        try container.encodeIfPresent(isbn, forKey: .isbn)
        try container.encodeIfPresent(publisher, forKey: .publisher)
        try container.encodeIfPresent(publicationDate, forKey: .publicationDate)
        try container.encodeIfPresent(description, forKey: .description)
        try container.encodeIfPresent(publicationDateText, forKey: .publicationDateText)
        try container.encodeIfPresent(publicationPlace, forKey: .publicationPlace)
        try container.encodeIfPresent(copyrightYear, forKey: .copyrightYear)
        try container.encodeIfPresent(coverData, forKey: .coverData)
        try container.encode(research, forKey: .research)
        try container.encode(alternateDocuments, forKey: .alternateDocuments)
    }
}

enum BookFormat: String, CaseIterable, Identifiable, Codable {
    case pdf = "PDF"
    case epub = "EPUB"
    case azw = "AZW"
    case azw3 = "AZW3"
    case mobi = "MOBI"
    case kepub = "KEPUB"
    
    var id: String { rawValue }
}

struct Library: Identifiable, Codable {
    var id = UUID()
    var name: String
    var pathString: String
    var books: [Book]
    var projectNames: [String]?
    var smartCollections: [ResearchSmartCollection]?
    /// Keyed by collection name. Optional so older catalogs still decode.
    var collectionInfo: [String: CollectionInfo]?
    /// Saved notebook passages, keyed by collection name.
    var notebooks: [String: [NotebookEntry]]?
}

struct Highlight: Identifiable, Codable {
    var id = UUID()
    var bookId: UUID
    var text: String
    var page: Int?
    var timestamp: Date
    var note: String? = nil
    
    enum CodingKeys: String, CodingKey {
        case id, bookId, text, page, timestamp, note
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        bookId = try container.decode(UUID.self, forKey: .bookId)
        text = try container.decode(String.self, forKey: .text)
        page = try container.decodeIfPresent(Int.self, forKey: .page)
        timestamp = try container.decode(Date.self, forKey: .timestamp)
        note = try container.decodeIfPresent(String.self, forKey: .note)
    }
    
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(bookId, forKey: .bookId)
        try container.encode(text, forKey: .text)
        try container.encodeIfPresent(page, forKey: .page)
        try container.encode(timestamp, forKey: .timestamp)
        try container.encodeIfPresent(note, forKey: .note)
    }
}

struct Note: Identifiable, Codable {
    var id = UUID()
    var bookId: UUID
    var content: String
    var page: Int?
    var timestamp: Date
    
    enum CodingKeys: String, CodingKey {
        case id, bookId, content, page, timestamp
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        bookId = try container.decode(UUID.self, forKey: .bookId)
        content = try container.decode(String.self, forKey: .content)
        page = try container.decodeIfPresent(Int.self, forKey: .page)
        timestamp = try container.decode(Date.self, forKey: .timestamp)
    }
    
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(bookId, forKey: .bookId)
        try container.encode(content, forKey: .content)
        try container.encodeIfPresent(page, forKey: .page)
        try container.encode(timestamp, forKey: .timestamp)
    }
}

struct AlternateDocument: Identifiable, Codable, Hashable {
    var id: UUID
    var title: String
    var filename: String
    var format: BookFormat

    nonisolated func book(relativeTo primary: Book) -> Book {
        var book = primary
        book.id = id
        book.title = title
        book.filePath = URL(fileURLWithPath: primary.filePath).deletingLastPathComponent().appendingPathComponent(filename).path
        book.format = format
        book.alternateDocuments = []
        return book
    }
}
