import Foundation

/// Finder-style sort fields for the bookshelf.
enum BookSortKey: String, CaseIterable, Identifiable, Codable {
    case name = "Name"
    case author = "Author"
    case dateAdded = "Date Added"
    case dateModified = "Date Modified"
    case lastRead = "Last Read"
    case size = "Size"
    case publicationDate = "Publication Date"
    case publication = "Publication"
    case publisher = "Publisher"
    case type = "Publication Type"
    case kind = "Kind"
    case rating = "Rating"

    var id: Self { self }

    /// Like Finder: names read A–Z, while dates, sizes, and ratings show the newest or largest first.
    var defaultAscending: Bool {
        switch self {
        case .dateAdded, .dateModified, .lastRead, .size, .publicationDate, .rating: false
        default: true
        }
    }

    /// Groups the Sort By menu the way Finder separates name, date, and other fields.
    static let menuGroups: [[BookSortKey]] = [
        [.name, .author],
        [.dateAdded, .dateModified, .lastRead],
        [.publicationDate, .publication, .publisher, .type],
        [.kind, .size, .rating],
    ]
}

enum BookSorter {
    /// Sorts books by one field. Missing values (no publisher, never read, …) always sort last,
    /// and ties fall back to the title so the order is stable.
    /// - Parameter modified: File modification dates, used for `.dateModified`.
    static func sorted(_ books: [Book], by key: BookSortKey, ascending: Bool, modified: [UUID: Date] = [:]) -> [Book] {
        books.sorted { a, b in
            switch compare(a, b, by: key, modified: modified) {
            case .some(.orderedAscending): return ascending
            case .some(.orderedDescending): return !ascending
            case .some(.orderedSame):
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            case .none:
                // Exactly one value is missing: the book that has a value comes first.
                return value(a, key, modified) != nil
            }
        }
    }

    /// nil when exactly one of the two books lacks a value for the key.
    private static func compare(_ a: Book, _ b: Book, by key: BookSortKey, modified: [UUID: Date]) -> ComparisonResult? {
        let left = value(a, key, modified), right = value(b, key, modified)
        switch (left, right) {
        case (nil, nil): return .orderedSame
        case (nil, _), (_, nil): return nil
        case let (.text(x)?, .text(y)?): return x.localizedStandardCompare(y)
        case let (.date(x)?, .date(y)?): return x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending)
        case let (.number(x)?, .number(y)?): return x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending)
        default: return .orderedSame
        }
    }

    private enum Value {
        case text(String), date(Date), number(Int64)
    }

    private static func value(_ book: Book, _ key: BookSortKey, _ modified: [UUID: Date]) -> Value? {
        func text(_ string: String?) -> Value? {
            let trimmed = (string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : .text(trimmed)
        }
        switch key {
        case .name: return text(book.title)
        case .author:
            // Sort by the first author's family name, as a reference list does.
            let unknown = book.author.localizedCaseInsensitiveCompare("Unknown author") == .orderedSame
            return unknown ? nil : text(PersonName.parse(book.author).first?.inverted)
        case .dateAdded: return .date(book.addedDate)
        case .dateModified: return modified[book.id].map { .date($0) }
        case .lastRead: return book.lastOpenDate.map { .date($0) }
        case .size: return .number(book.fileSize)
        case .publicationDate: return publicationSortText(book).map { .text($0) }
        case .publication: return text(book.research.container)
        case .publisher: return text(book.publisher)
        case .type: return .text(book.research.kind.rawValue)
        case .kind: return .text(book.kindLabel)
        case .rating: return .number(Int64(book.rating ?? 0))
        }
    }

    /// "2021", "2021-03", and "March 2021" become comparable "2021-03-00"-style keys.
    static func publicationSortText(_ book: Book) -> String? {
        if let text = book.publicationDateText,
           let yearRange = text.range(of: #"\b[12]\d{3}\b"#, options: .regularExpression) {
            let year = String(text[yearRange])
            let rest = text[yearRange.upperBound...]
            let numbers = rest.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.prefix(2)
            let month = numbers.first.map { String(format: "%02d", min($0, 12)) } ?? "00"
            let day = numbers.dropFirst().first.map { String(format: "%02d", min($0, 31)) } ?? "00"
            return "\(year)-\(month)-\(day)"
        }
        if let date = book.publicationDate {
            let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        }
        return nil
    }

    /// File modification dates, read in one pass. Annotating a PDF updates its date, as in Finder.
    nonisolated static func modificationDates(for books: [Book]) -> [UUID: Date] {
        var dates: [UUID: Date] = [:]
        for book in books where book.hasFile {
            if let date = try? URL(fileURLWithPath: book.filePath).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                dates[book.id] = date
            }
        }
        return dates
    }
}

/// Lets Table column headers drive the shelf sort. The bookshelf sorts with `BookSorter`;
/// this comparator only records which column and direction were chosen.
struct BookColumnComparator: SortComparator, Hashable {
    var key: BookSortKey
    var order: SortOrder

    init(_ key: BookSortKey, order: SortOrder = .forward) {
        self.key = key
        self.order = order
    }

    func compare(_ lhs: Book, _ rhs: Book) -> ComparisonResult {
        let sorted = BookSorter.sorted([lhs, rhs], by: key, ascending: order == .forward)
        if lhs.id == rhs.id { return .orderedSame }
        return sorted.first?.id == lhs.id ? .orderedAscending : .orderedDescending
    }
}
