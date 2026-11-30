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

/// What the bookshelf shows: the sidebar choice, filters, search text, and sort order.
struct BookFilter: Equatable {
    var category: BookCategory?
    var format: BookFormat?
    var referenceKind: ReferenceKind?
    var flag: BookFlag?
    var flaggedOnly = false
    var conflictsOnly = false
    var tag = ""
    var genre: FictionGenre?
    var recentlyReadOnly = false
    /// Only records with a placeholder title or an unknown author.
    var missingDetailsOnly = false
    var projectName: String?
    var query = ""
    var sort = BookSortKey.dateAdded
    var ascending = false

    /// Every condition except the search text.
    func matchesFilters(_ book: Book) -> Bool {
        (category == nil || book.category == category) &&
        (format == nil || (book.hasFile && book.format == format)) &&
        (referenceKind == nil || book.research.kind == referenceKind) &&
        (flag == nil || book.flag == flag) &&
        (!flaggedOnly || book.flag != nil) &&
        (!conflictsOnly || book.conflictOf != nil) &&
        (tag.isEmpty || book.tags.contains(tag)) &&
        (genre == nil || book.genre == genre) &&
        (!recentlyReadOnly || book.lastOpenDate != nil) &&
        (!missingDetailsOnly || MetadataRetrieval.needsTitleOrAuthor(book)) &&
        (projectName.map { book.research.projects[$0] != nil } ?? true)
    }

    func matches(_ book: Book) -> Bool {
        matchesFilters(book) && (query.isEmpty || BookSearchText.text(for: book).contains(BookSearchText.fold(query)))
    }

    /// - Parameter search: Search text already prepared for these books, if any.
    func apply(to books: [Book], modified: [UUID: Date] = [:], search: BookSearchIndex? = nil) -> [Book] {
        let needle = BookSearchText.fold(query)
        let matching = books.filter { book in
            matchesFilters(book) && (needle.isEmpty || (search?.text(for: book) ?? BookSearchText.text(for: book)).contains(needle))
        }
        return BookSorter.sorted(matching, by: sort, ascending: ascending, modified: modified)
    }

    /// The same filter without its search text.
    var withoutQuery: BookFilter {
        var copy = self
        copy.query = ""
        return copy
    }
}

/// The text the shelf search looks in, folded so a plain substring test matches regardless of
/// case, accents, or character width, as `localizedStandardContains` does.
enum BookSearchText {
    static func fields(_ book: Book) -> [String] {
        [book.title, book.author, book.series ?? "", book.genre?.rawValue ?? "", book.research.container] + book.tags
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }

    /// Fields are joined with a separator no one types, so a match cannot span two fields.
    static func text(for book: Book) -> String {
        fold(fields(book).joined(separator: "\u{1F}"))
    }
}

/// Each record's folded search text, rebuilt only for records whose searchable fields changed.
/// Folding every record's text on each keystroke was most of the cost of searching.
final class BookSearchIndex {
    private var entries: [UUID: (fields: [String], text: String)] = [:]
    /// Kept so its storage cannot be reused by a different array while it is compared against.
    private var indexed: [Book] = []

    func prepare(_ books: [Book]) {
        guard BookListCache.storage(books) != BookListCache.storage(indexed) else { return }
        var updated: [UUID: (fields: [String], text: String)] = [:]
        updated.reserveCapacity(books.count)
        for book in books {
            let fields = BookSearchText.fields(book)
            if let entry = entries[book.id], entry.fields == fields {
                updated[book.id] = entry
            } else {
                updated[book.id] = (fields, BookSearchText.fold(fields.joined(separator: "\u{1F}")))
            }
        }
        entries = updated
        indexed = books
    }

    func text(for book: Book) -> String {
        entries[book.id]?.text ?? BookSearchText.text(for: book)
    }
}

/// Remembers the last filtered and sorted shelf. A large library takes tens of milliseconds to
/// filter and sort, and the shelf view is redrawn for changes that do not affect it, such as
/// selecting a book.
final class BookListCache {
    /// Kept so its storage cannot be reused by a different array while it is compared against.
    private var books: [Book] = []
    private var filter: BookFilter?
    private var modified: [UUID: Date] = [:]
    private var result: [Book] = []
    private let search = BookSearchIndex()

    func books(_ books: [Book], filter: BookFilter, modified: [UUID: Date]) -> [Book] {
        // The library replaces its array on every change, so the same storage means the same
        // records. Comparing records instead would miss changes `Book` equality ignores.
        let sameRecords = modified == self.modified && Self.storage(books) == Self.storage(self.books)
        if sameRecords, filter == self.filter { return result }
        if !filter.query.isEmpty { search.prepare(books) }

        let needle = BookSearchText.fold(filter.query)
        let previousNeedle = BookSearchText.fold(self.filter?.query ?? "")
        if sameRecords, let previous = self.filter, previous.withoutQuery == filter.withoutQuery,
           !previousNeedle.isEmpty, needle.contains(previousNeedle) {
            // Typing more narrows the last results, which are already filtered and sorted.
            result = result.filter { search.text(for: $0).contains(needle) }
        } else {
            result = filter.apply(to: books, modified: modified, search: filter.query.isEmpty ? nil : search)
        }
        self.books = books
        self.filter = filter
        self.modified = modified
        return result
    }

    static func storage(_ books: [Book]) -> UnsafeRawPointer? {
        books.withUnsafeBufferPointer { $0.baseAddress.map(UnsafeRawPointer.init) }
    }
}

/// Compares record arrays by identity: the library replaces its array on every change, so the
/// same storage means the same records. Use it in the inputs of a cached result.
struct BookArrayIdentity: Equatable {
    /// Kept so its storage cannot be reused by a different array while it is compared against.
    let books: [Book]

    static func == (lhs: Self, rhs: Self) -> Bool {
        BookListCache.storage(lhs.books) == BookListCache.storage(rhs.books)
    }
}

/// Keeps a computed value until its inputs change, for results that are expensive to compute
/// and read many times while a view draws.
final class ViewMemo<Key: Equatable, Value> {
    private var key: Key?
    private var value: Value?

    func value(for key: Key, compute: () -> Value) -> Value {
        if let value, key == self.key { return value }
        let computed = compute()
        self.key = key
        value = computed
        return computed
    }
}
