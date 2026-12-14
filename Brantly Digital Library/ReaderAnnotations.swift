import Foundation

enum ReaderAnnotationFormat: String, Codable, Sendable {
    case pdf
    case epub
}

struct ReaderAnnotation: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var bookID: UUID?
    var format: ReaderAnnotationFormat
    var chapterID: String
    var chapterTitle: String
    var pageIndex: Int?
    var quote: String
    var note: String
    let created: Date
    var modified: Date
    var style: String?
    var colorHex: String?
    var tags: [String]
    var prefix: String
    var suffix: String
    var startPath: String
    var startOffset: Int?
    var endPath: String
    var endOffset: Int?

    init(
        id: UUID = UUID(),
        bookID: UUID? = nil,
        chapterID: String,
        chapterTitle: String,
        quote: String,
        note: String,
        created: Date = Date(),
        modified: Date? = nil,
        style: String? = nil,
        colorHex: String? = nil,
        tags: [String] = [],
        prefix: String = "",
        suffix: String = "",
        startPath: String = "",
        startOffset: Int? = nil,
        endPath: String = "",
        endOffset: Int? = nil
    ) {
        self.id = id
        self.bookID = bookID
        format = .epub
        self.chapterID = chapterID
        self.chapterTitle = chapterTitle
        pageIndex = nil
        self.quote = quote
        self.note = note
        self.created = created
        self.modified = modified ?? created
        self.style = style
        self.colorHex = colorHex
        self.tags = tags
        self.prefix = prefix
        self.suffix = suffix
        self.startPath = startPath
        self.startOffset = startOffset
        self.endPath = endPath
        self.endOffset = endOffset
    }

    init(
        id: UUID = UUID(),
        bookID: UUID,
        pageIndex: Int,
        quote: String,
        note: String,
        created: Date = Date(),
        modified: Date? = nil,
        style: String? = nil,
        colorHex: String? = nil,
        tags: [String] = []
    ) {
        self.id = id
        self.bookID = bookID
        format = .pdf
        chapterID = ""
        chapterTitle = ""
        self.pageIndex = pageIndex
        self.quote = quote
        self.note = note
        self.created = created
        self.modified = modified ?? created
        self.style = style
        self.colorHex = colorHex
        self.tags = tags
        prefix = ""
        suffix = ""
        startPath = ""
        startOffset = nil
        endPath = ""
        endOffset = nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, bookID, format, chapterID, chapterTitle, pageIndex, quote, note, created
        case modified, style, colorHex, tags, prefix, suffix
        case startPath, startOffset, endPath, endOffset
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        bookID = try values.decodeIfPresent(UUID.self, forKey: .bookID)
        format = try values.decodeIfPresent(ReaderAnnotationFormat.self, forKey: .format) ?? .epub
        chapterID = try values.decodeIfPresent(String.self, forKey: .chapterID) ?? ""
        chapterTitle = try values.decodeIfPresent(String.self, forKey: .chapterTitle) ?? ""
        pageIndex = try values.decodeIfPresent(Int.self, forKey: .pageIndex)
        quote = try values.decodeIfPresent(String.self, forKey: .quote) ?? ""
        note = try values.decodeIfPresent(String.self, forKey: .note) ?? ""
        created = try values.decodeIfPresent(Date.self, forKey: .created) ?? Date()
        modified = try values.decodeIfPresent(Date.self, forKey: .modified) ?? created
        style = try values.decodeIfPresent(String.self, forKey: .style)
        colorHex = try values.decodeIfPresent(String.self, forKey: .colorHex)
        tags = try values.decodeIfPresent([String].self, forKey: .tags) ?? []
        prefix = try values.decodeIfPresent(String.self, forKey: .prefix) ?? ""
        suffix = try values.decodeIfPresent(String.self, forKey: .suffix) ?? ""
        startPath = try values.decodeIfPresent(String.self, forKey: .startPath) ?? ""
        startOffset = try values.decodeIfPresent(Int.self, forKey: .startOffset)
        endPath = try values.decodeIfPresent(String.self, forKey: .endPath) ?? ""
        endOffset = try values.decodeIfPresent(Int.self, forKey: .endOffset)
    }
}

typealias EPUBAnnotation = ReaderAnnotation

struct ReaderAnnotationStore: Sendable {
    private struct Document: Codable {
        var version = 1
        var annotations: [ReaderAnnotation]
    }

    let libraryDirectory: URL

    func load(bookID: UUID) throws -> [ReaderAnnotation] {
        let url = fileURL(bookID: bookID)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var annotations: [ReaderAnnotation]
        if let document = try? decoder.decode(Document.self, from: data) {
            annotations = document.annotations
        } else {
            annotations = try decoder.decode([ReaderAnnotation].self, from: data)
        }
        return annotations.map { annotation in
            var normalized = annotation
            normalized.bookID = bookID
            return normalized
        }
    }

    func save(_ annotations: [ReaderAnnotation], bookID: UUID) throws {
        try write(annotations, bookID: bookID)
    }

    func save(
        _ annotations: [ReaderAnnotation],
        bookID: UUID,
        replacing format: ReaderAnnotationFormat
    ) throws {
        let preserved = try load(bookID: bookID).filter { $0.format != format }
        try write(preserved + annotations, bookID: bookID)
    }

    private func write(_ annotations: [ReaderAnnotation], bookID: UUID) throws {
        let directory = annotationsDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let normalized = annotations.map { annotation in
            var copy = annotation
            copy.bookID = bookID
            return copy
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(Document(annotations: normalized)).write(to: fileURL(bookID: bookID), options: .atomic)
    }

    func fileURL(bookID: UUID) -> URL {
        annotationsDirectory.appendingPathComponent(bookID.uuidString).appendingPathExtension("json")
    }

    private var annotationsDirectory: URL {
        libraryDirectory.appendingPathComponent("Annotations", isDirectory: true)
    }
}
