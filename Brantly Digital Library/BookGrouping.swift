import Foundation

/// Decides which import files are other formats of the same book, so a PDF and an EPUB of one
/// title become one record with two versions instead of two records.
nonisolated enum BookGrouping {
    /// A file being imported, or a book already in the library.
    struct Candidate: Sendable {
        var id: UUID
        var isExisting: Bool
        /// Formats already present: the primary file and its other versions.
        var formats: Set<BookFormat>
        var isbn: String?
        /// ISBNs of every edition of the same work, from Open Library.
        var relatedISBNs: Set<String> = []
        var title: String
        var author: String
        var fileStem: String?
        /// Higher is a better record to keep: an ISBN match, catalog metadata, a PDF.
        var quality: Int = 0
    }

    enum Decision: Equatable, Sendable {
        /// Imported as its own record.
        case standalone
        /// Imported as the record other formats attach to.
        case primary
        /// Added to another record as another format.
        case attach(to: UUID)
        /// The same book in a format that record already has.
        case duplicate(of: UUID)
    }

    /// Decisions for each import candidate. Existing books only serve as targets.
    static func decide(_ candidates: [Candidate]) -> [UUID: Decision] {
        var parent = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0.id) })
        func root(_ id: UUID) -> UUID {
            var id = id
            while let next = parent[id], next != id { id = next }
            return id
        }
        var firstByKey: [String: UUID] = [:]
        for candidate in candidates {
            for key in keys(for: candidate) {
                if let first = firstByKey[key] {
                    parent[root(candidate.id)] = root(first)
                } else {
                    firstByKey[key] = candidate.id
                }
            }
        }

        var groups: [UUID: [Candidate]] = [:]
        for candidate in candidates { groups[root(candidate.id), default: []].append(candidate) }

        var decisions: [UUID: Decision] = [:]
        for group in groups.values {
            let imports = group.filter { !$0.isExisting }
                .sorted { ($0.quality, $0.formats.contains(.pdf) ? 1 : 0) > ($1.quality, $1.formats.contains(.pdf) ? 1 : 0) }
            guard !imports.isEmpty else { continue }
            if group.count == 1 {
                decisions[imports[0].id] = .standalone
                continue
            }
            // Add to the library's record when there is one; otherwise the best file leads.
            let existing = group.filter(\.isExisting).max { $0.formats.count < $1.formats.count }
            let target = existing ?? imports[0]
            var formats = target.formats
            if existing == nil { decisions[target.id] = .primary }
            for candidate in imports where candidate.id != target.id {
                let format = candidate.formats.first
                if let format, formats.contains(format) {
                    decisions[candidate.id] = .duplicate(of: target.id)
                } else {
                    decisions[candidate.id] = .attach(to: target.id)
                    if let format { formats.insert(format) }
                }
            }
        }
        return decisions
    }

    /// Keys that identify the same book: ISBN (any edition of the work), title and first
    /// author, and, for files being imported, the file name without its extension.
    static func keys(for candidate: Candidate) -> [String] {
        var keys: [String] = []
        if let isbn = candidate.isbn.flatMap(BookMetadataService.normalizedISBN) { keys.append("isbn:" + isbn13(isbn)) }
        keys += candidate.relatedISBNs.map { "isbn:" + isbn13($0) }
        if let title = titleKey(title: candidate.title, author: candidate.author) { keys.append("title:" + title) }
        if !candidate.isExisting, let stem = candidate.fileStem.flatMap(stemKey) { keys.append("file:" + stem) }
        return keys
    }

    /// The main title (before any subtitle) with the first author's family name. Short titles are
    /// skipped because they collide too easily ("Notes", "Poems").
    static func titleKey(title: String, author: String) -> String? {
        // A placeholder author would make unrelated books with the same title match.
        let unknown = author.trimmingCharacters(in: .whitespaces)
        guard !unknown.isEmpty, unknown.localizedCaseInsensitiveCompare("Unknown author") != .orderedSame else { return nil }
        let main = title.components(separatedBy: ":").first ?? title
        let words = TitleAnalysis.words(main)
        guard words.count >= 2 || words.joined().count >= 8,
              let family = TitleAnalysis.familyNames(author).first else { return nil }
        return words.joined(separator: " ") + "|" + family
    }

    /// A file name with its extension and download tags removed, so "Sandworm (z-lib.org).pdf"
    /// and "Sandworm.epub" match.
    static func stemKey(_ stem: String) -> String? {
        let words = TitleAnalysis.words(TitleAnalysis.parse(stem).title)
        let key = words.joined(separator: " ")
        return key.count >= 6 ? key : nil
    }

    /// The ISBN-13 form, so ISBN-10 and ISBN-13 of one edition compare equal.
    static func isbn13(_ isbn: String) -> String {
        let digits = isbn.uppercased().filter { $0.isNumber || $0 == "X" }
        guard digits.count == 10 else { return digits }
        let body = "978" + digits.prefix(9)
        let sum = body.enumerated().reduce(0) { total, pair in
            total + (pair.element.wholeNumberValue ?? 0) * (pair.offset.isMultiple(of: 2) ? 1 : 3)
        }
        return body + String((10 - sum % 10) % 10)
    }
}
