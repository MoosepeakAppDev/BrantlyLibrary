import Foundation

/// One catalog record's JSON exactly as it appears in catalog.json, compared byte for byte.
/// Every byte is hashed, since records often begin alike, such as books imported in the same
/// second sharing their added date.
nonisolated struct CatalogRecordBytes: Hashable, Sendable {
    let data: Data
    private let digest: Int

    init(_ data: Data) {
        self.data = data
        var hasher = Hasher()
        data.withUnsafeBytes { hasher.combine(bytes: $0) }
        digest = hasher.finalize()
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.digest == rhs.digest && lhs.data == rhs.data }
    func hash(into hasher: inout Hasher) { hasher.combine(digest) }
}

/// The records of the last catalog read, keyed by their JSON, so reading the catalog again after
/// another device changed it decodes only the records whose JSON differs.
///
/// Decoding the same bytes always gives the same record, so a reused record is exactly what
/// decoding would have produced. Records are kept as stored: paths are not yet resolved against
/// the library folder, which is still checked for every record on each read.
nonisolated struct CatalogRecordCache: Sendable {
    fileprivate(set) var records: [CatalogRecordBytes: Book] = [:]
    /// Each record as stored, with its JSON, keyed by ID: ready-made input for quick saves, so a
    /// loaded catalog need not be encoded again. Records with an inline cover are left out, since
    /// saving moves the cover out of the catalog and so must encode them anew.
    fileprivate(set) var encoded: [UUID: (book: Book, json: Data)] = [:]
    /// How many records the read that made this cache had to decode; the rest were reused.
    fileprivate(set) var decodedCount = 0

    var isEmpty: Bool { records.isEmpty }
}

nonisolated enum CatalogRecords {
    /// Where the records sit in catalog JSON, as byte offsets from the start of the data.
    struct Layout: Equatable {
        /// The contents of the top-level "books" array, between its brackets.
        var arrayContents: Range<Int>
        /// Each record in the array, without surrounding whitespace or commas.
        var records: [Range<Int>]
    }

    /// Finds the records of a catalog without decoding them. Returns nil when the data is not a
    /// JSON object with a top-level "books" array; the catalog is then decoded as a whole.
    static func layout(of data: Data) -> Layout? {
        data.withUnsafeBytes { bytes in
            var scanner = Scanner(bytes: bytes)
            return scanner.catalogLayout()
        }
    }

    /// Decodes a catalog as stored. With a cache, records whose JSON is unchanged since the cache
    /// was made are reused, and the returned cache describes this catalog for the next read.
    /// - Parameter cache: Nil to decode the whole catalog without making a cache, such as when
    ///   only checking that a catalog is valid.
    static func decode(_ data: Data, reusing cache: CatalogRecordCache?, decoder: JSONDecoder) throws -> (library: Library, cache: CatalogRecordCache?) {
        guard let cache, let layout = layout(of: data) else {
            return (try decoder.decode(Library.self, from: data), nil)
        }
        let start = data.startIndex
        // Slices share the catalog's storage rather than copying it.
        let slices = layout.records.map { CatalogRecordBytes(data[(start + $0.lowerBound)..<(start + $0.upperBound)]) }
        let missing = cache.isEmpty ? slices.count : slices.count { cache.records[$0] == nil }

        var library: Library
        let decodesAll = missing > slices.count / 4
        // A single decode is faster than many small ones once much of the catalog has changed.
        if decodesAll {
            library = try decoder.decode(Library.self, from: data)
            guard library.books.count == slices.count else { return (library, nil) }
        } else {
            var shell = Data(data[start..<(start + layout.arrayContents.lowerBound)])
            shell.append(data[(start + layout.arrayContents.upperBound)...])
            library = try decoder.decode(Library.self, from: shell)
            library.books = try slices.map { try cache.records[$0] ?? decoder.decode(Book.self, from: $0.data) }
        }

        var next = CatalogRecordCache()
        next.decodedCount = decodesAll ? slices.count : missing
        next.records.reserveCapacity(slices.count)
        next.encoded.reserveCapacity(slices.count)
        for (slice, book) in zip(slices, library.books) {
            next.records[slice] = book
            if book.coverData == nil { next.encoded[book.id] = (book, slice.data) }
        }
        return (library, next)
    }

    /// Walks JSON bytes just far enough to find values, without building them.
    private struct Scanner {
        let bytes: UnsafeRawBufferPointer
        var index = 0

        private static let quote = UInt8(ascii: "\""), backslash = UInt8(ascii: "\\")
        private static let openBrace = UInt8(ascii: "{"), closeBrace = UInt8(ascii: "}")
        private static let openBracket = UInt8(ascii: "["), closeBracket = UInt8(ascii: "]")
        private static let comma = UInt8(ascii: ","), colon = UInt8(ascii: ":")
        private static let booksKey = Array("books".utf8)

        init(bytes: UnsafeRawBufferPointer) { self.bytes = bytes }

        private var current: UInt8? { index < bytes.count ? bytes[index] : nil }

        private mutating func skipWhitespace() {
            while let byte = current, byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 { index += 1 }
        }

        private mutating func consume(_ byte: UInt8) -> Bool {
            guard current == byte else { return false }
            index += 1
            return true
        }

        /// Moves past a string that starts at the current byte; returns the range of its contents.
        private mutating func skipString() -> Range<Int>? {
            guard consume(Self.quote), let base = bytes.baseAddress else { return nil }
            let start = index
            // Most of a catalog is text inside strings, so jump from quote to quote rather than
            // stepping through every byte.
            while index < bytes.count,
                  let found = memchr(base + index, Int32(Self.quote), bytes.count - index) {
                let end = base.distance(to: UnsafeRawPointer(found))
                // A quote after an odd number of backslashes is escaped and part of the string.
                var backslashes = 0
                while end - backslashes - 1 >= start, bytes[end - backslashes - 1] == Self.backslash { backslashes += 1 }
                index = end + 1
                if backslashes % 2 == 0 { return start..<end }
            }
            return nil
        }

        /// Moves past any JSON value that starts at the current byte.
        private mutating func skipValue() -> Bool {
            guard let first = current else { return false }
            switch first {
            case Self.quote:
                return skipString() != nil
            case Self.openBrace, Self.openBracket:
                var depth = 0
                while let byte = current {
                    switch byte {
                    case Self.quote:
                        guard skipString() != nil else { return false }
                        continue
                    case Self.openBrace, Self.openBracket: depth += 1
                    case Self.closeBrace, Self.closeBracket: depth -= 1
                    default: break
                    }
                    index += 1
                    if depth == 0 { return true }
                }
                return false
            default:
                // A number, true, false, or null runs until the next separator.
                let start = index
                while let byte = current, byte != Self.comma, byte != Self.closeBrace, byte != Self.closeBracket,
                      byte != 0x20, byte != 0x0A, byte != 0x0D, byte != 0x09 {
                    index += 1
                }
                return index > start
            }
        }

        mutating func catalogLayout() -> Layout? {
            skipWhitespace()
            guard consume(Self.openBrace) else { return nil }
            while true {
                skipWhitespace()
                guard let key = skipString() else { return nil }
                skipWhitespace()
                guard consume(Self.colon) else { return nil }
                skipWhitespace()
                if bytes[key].elementsEqual(Self.booksKey) {
                    return booksLayout()
                }
                guard skipValue() else { return nil }
                skipWhitespace()
                guard consume(Self.comma) else { return nil }
            }
        }

        private mutating func booksLayout() -> Layout? {
            guard consume(Self.openBracket) else { return nil }
            let contentsStart = index
            var records: [Range<Int>] = []
            skipWhitespace()
            if current == Self.closeBracket {
                return Layout(arrayContents: contentsStart..<index, records: [])
            }
            while true {
                let start = index
                guard skipValue() else { return nil }
                records.append(start..<index)
                skipWhitespace()
                if consume(Self.comma) {
                    skipWhitespace()
                    continue
                }
                guard current == Self.closeBracket else { return nil }
                return Layout(arrayContents: contentsStart..<index, records: records)
            }
        }
    }
}
