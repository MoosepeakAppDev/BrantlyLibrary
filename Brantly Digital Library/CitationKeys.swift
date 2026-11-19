import Foundation

/// Stable BibTeX citation keys in the common "authorYEARword" form (e.g. "lecun2015deep").
/// Once stored on a record, a key never changes unless the user edits it, so LaTeX and
/// Markdown documents that cite it keep working after re-exporting.
enum CitationKeys {
    private static let stopwords: Set<String> = ["a", "an", "the", "on", "of", "in", "for", "and", "to", "with", "from",
                                                 "at", "by", "is", "are", "how", "what", "why", "toward", "towards"]

    /// Lowercase ASCII letters and digits only: "Müller-Lüdenscheidt" → "mullerludenscheidt".
    static func ascii(_ text: String) -> String {
        text.applyingTransform(.toLatin, reverse: false)?
            .applyingTransform(.stripDiacritics, reverse: false)?
            .lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) } ?? ""
    }

    /// The key a record would get if it had none, before making it unique.
    static func suggested(for book: Book) -> String {
        let names = PersonName.parse(book.author.localizedCaseInsensitiveCompare("Unknown author") == .orderedSame ? "" : book.author)
        let person = names.first ?? PersonName.parse(book.research.editors).first
        // Organizations contribute their first word ("World Health Organization" → "world").
        let name = person.map { ascii($0.isOrganization ? String($0.family.split(separator: " ").first ?? "") : $0.family) } ?? ""
        let titleWords = book.title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { ascii(String($0)) }
        let word = titleWords.first { !$0.isEmpty && !stopwords.contains($0) } ?? ""
        let year = CitationFormatter.year(book) ?? ""
        let key = (name.isEmpty ? word : name) + year + (name.isEmpty ? "" : word)
        return key.isEmpty ? "ref" : key
    }

    /// Appends a, b, c… (then aa, ab…) until the key is not taken.
    static func unique(_ base: String, taken: Set<String>) -> String {
        guard taken.contains(base) else { return base }
        var index = 0
        while true {
            var suffix = ""
            var value = index
            repeat {
                suffix = String(UnicodeScalar(UInt8(97 + value % 26))) + suffix
                value = value / 26 - 1
            } while value >= 0
            if !taken.contains(base + suffix) { return base + suffix }
            index += 1
        }
    }

    /// Gives every record without a key a unique one. Existing keys are kept as they are.
    static func assigningMissing(_ books: [Book], library: [Book]) -> [Book] {
        var taken = Set(library.map(\.research.citationKey).filter { !$0.isEmpty })
        return books.map { book in
            guard book.research.citationKey.isEmpty else { return book }
            var keyed = book
            keyed.research.citationKey = unique(suggested(for: book), taken: taken)
            taken.insert(keyed.research.citationKey)
            return keyed
        }
    }
}

extension LibraryManager {
    /// Stores keys for any of these records that lack one, and returns the records with keys.
    @discardableResult
    func assignCitationKeys(_ selection: [Book]) -> [Book] {
        let current = selection.compactMap { book in books.first { $0.id == book.id } ?? book }
        let keyed = CitationKeys.assigningMissing(current, library: books)
        let changed = zip(current, keyed).filter { $0.research.citationKey != $1.research.citationKey }.map(\.1)
        if !changed.isEmpty {
            // Keys may go straight into a document, so store them before returning.
            updateBooks(changed)
            flushPendingSave()
        }
        return keyed
    }
}
