import Foundation

/// A problem with a record's title that a catalog match could fix.
nonisolated enum TitleIssue: String, Sendable, Hashable, CaseIterable {
    case fileName = "File name"
    case downloadTag = "Download tag"
    case authorInTitle = "Author in title"
    case allCaps = "All caps"
    case missingSubtitle = "Missing subtitle"
    case differsFromCatalog = "Differs from catalog"
}

/// Reads titles that came from file names or careless metadata and proposes clean ones.
nonisolated enum TitleAnalysis {
    /// A best-effort reading of a file name such as "Rid, Thomas - Cyber War Will Not Take Place (2013) (z-lib.org).pdf".
    struct Parsed: Sendable, Equatable {
        var title: String
        var author: String?
        var year: String?
    }

    // MARK: Issues

    static func issues(title: String, fileStem: String? = nil, catalogTitle: String? = nil) -> [TitleIssue] {
        var found: [TitleIssue] = []
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        if trimmed == fileStem || looksLikeFileName(trimmed) { found.append(.fileName) }
        if containsDownloadTag(trimmed) { found.append(.downloadTag) }
        if parse(trimmed).author != nil { found.append(.authorInTitle) }
        if isAllCaps(trimmed) { found.append(.allCaps) }
        if let catalogTitle, !catalogTitle.isEmpty {
            let current = words(trimmed), catalog = words(catalogTitle)
            if catalogTitle.contains(":"), !trimmed.contains(":"), !current.isEmpty,
               catalog.starts(with: current), catalog.count > current.count {
                found.append(.missingSubtitle)
            } else if current != catalog {
                found.append(.differsFromCatalog)
            }
        }
        return found
    }

    // Compiled once: the library sidebar checks every record's title.
    private static let fileExtension = try! NSRegularExpression(pattern: #"\.(pdf|epub|mobi|azw3?|kepub)$"#, options: .caseInsensitive)
    private static let numberOrUUID = try! NSRegularExpression(pattern: #"^\d+$|^[0-9A-Fa-f-]{32,36}$"#)

    static func looksLikeFileName(_ title: String) -> Bool {
        let range = NSRange(title.startIndex..., in: title)
        if fileExtension.firstMatch(in: title, range: range) != nil { return true }
        if numberOrUUID.firstMatch(in: title, range: range) != nil { return true }
        // Underscores or dots standing in for spaces.
        return !title.contains(" ") && (title.contains("_") || title.filter { $0 == "." }.count >= 2)
    }

    static func containsDownloadTag(_ title: String) -> Bool {
        title.range(of: downloadTagPattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func isAllCaps(_ title: String) -> Bool {
        let letters = title.filter(\.isLetter)
        return letters.count >= 6 && letters == letters.uppercased()
    }

    // MARK: Parsing

    /// Splits a file-name style title into title, author, and year, removing download tags.
    static func parse(_ raw: String) -> Parsed {
        var text = raw.trimmingCharacters(in: .whitespaces)
        text = text.replacingOccurrences(of: #"\.(pdf|epub|mobi|azw3?|kepub)$"#, with: "", options: [.regularExpression, .caseInsensitive])
        if !text.contains(" ") { text = text.replacingOccurrences(of: #"[_.]+"#, with: " ", options: .regularExpression) }
        text = text.replacingOccurrences(of: "_", with: " ")
        // Bracketed tags: (z-lib.org), [Libgen], (EPUB), (Retail), {ebook}.
        text = text.replacingOccurrences(of: #"\s*[\(\[\{][^\)\]\}]*(z-?lib|libgen|ebook|epub|pdf|mobi|azw|retail|www\.|\.com|\.org)[^\)\]\}]*[\)\]\}]"#,
                                         with: "", options: [.regularExpression, .caseInsensitive])
        var year: String?
        if let match = text.range(of: #"\s*[\(\[]((?:1[5-9]|20)\d{2})[\)\]]"#, options: .regularExpression) {
            year = String(text[match]).filter(\.isNumber)
            text.removeSubrange(match)
        }
        text = text.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " -–—_."))

        var author: String?
        let parts = text.components(separatedBy: " - ")
        if parts.count >= 2 {
            let first = parts[0].trimmingCharacters(in: .whitespaces)
            let rest = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces)
            let last = parts[parts.count - 1].trimmingCharacters(in: .whitespaces)
            // Library downloads use "Author - Title"; some use "Title - Author". Prefer the side
            // that reads as names.
            if looksLikeNames(first) || !looksLikeNames(last) {
                author = first
                text = rest
            } else {
                author = last
                text = parts.dropLast().joined(separator: " - ").trimmingCharacters(in: .whitespaces)
            }
        }
        if isAllCaps(text) { text = titleCased(text) }
        return Parsed(title: text, author: author, year: year)
    }

    /// "Rid, Thomas", "Thomas Rid", or "Rid T., Buchanan B." read as names; long phrases do not.
    static func looksLikeNames(_ text: String) -> Bool {
        let words = text.split(separator: " ")
        guard !words.isEmpty, words.count <= 6, text.rangeOfCharacter(from: .decimalDigits) == nil else { return false }
        if text.contains(",") || text.contains("&") || text.contains(";") { return true }
        let capitalized = words.filter { $0.first?.isUppercase == true }
        let lowercaseJoiners: Set<Substring> = ["de", "van", "von", "der", "da", "la", "le", "and"]
        return words.count <= 4 && capitalized.count + words.filter { lowercaseJoiners.contains($0) }.count == words.count
            && !words.contains { ["The", "A", "An", "Of", "In", "On", "To"].contains(String($0)) }
    }

    /// Title case for titles typed in capitals, keeping short words lowercase after the first.
    static func titleCased(_ text: String) -> String {
        let small: Set<String> = ["a", "an", "and", "as", "at", "but", "by", "for", "in", "nor", "of", "on", "or", "the", "to", "up", "via", "vs"]
        var afterColon = true
        return text.lowercased().split(separator: " ", omittingEmptySubsequences: false).enumerated().map { index, word -> String in
            defer { afterColon = word.hasSuffix(":") }
            let plain = String(word)
            if index > 0, !afterColon, small.contains(plain.trimmingCharacters(in: .punctuationCharacters)) { return plain }
            return plain.prefix(1).uppercased() + plain.dropFirst()
        }.joined(separator: " ")
    }

    /// Library catalogs record titles in sentence case ("The decision to attack : military …").
    /// Converts those to headline case, keeping capitals already present (names, acronyms).
    static func headlineCased(_ title: String) -> String {
        let cleaned = title.replacingOccurrences(of: #"\s+:\s*"#, with: ": ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " /:;.,"))
        let small: Set<String> = ["a", "an", "and", "as", "at", "but", "by", "for", "in", "nor", "of", "on", "or", "the", "to", "up", "via", "vs"]
        let wordsInTitle = cleaned.split(separator: " ")
        let significant = wordsInTitle.dropFirst().filter { !small.contains($0.lowercased()) && $0.first?.isLetter == true }
        // Sentence case leaves ordinary words lowercase; headline-case titles have none.
        guard significant.contains(where: { $0 == $0.lowercased() }) else { return cleaned }
        var startsClause = true
        return wordsInTitle.map { word -> String in
            defer { startsClause = word.hasSuffix(":") || word.hasSuffix("?") || word.hasSuffix("—") }
            let plain = String(word)
            if !startsClause, small.contains(plain.lowercased()) { return plain.lowercased() }
            // Capitalize each all-lowercase hyphenated part ("decision-making" → "Decision-Making");
            // words with capitals already ("NATO", "iPhone") are kept.
            return plain.split(separator: "-", omittingEmptySubsequences: false)
                .map { $0 == $0.lowercased() ? $0.prefix(1).uppercased() + $0.dropFirst() : String($0) }
                .joined(separator: "-")
        }.joined(separator: " ")
    }

    // MARK: Matching

    /// Word overlap between two titles from 0 to 1, ignoring case, accents, punctuation, and articles.
    static func similarity(_ first: String, _ second: String) -> Double {
        let a = Set(words(first)), b = Set(words(second))
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        return Double(2 * a.intersection(b).count) / Double(a.count + b.count)
    }

    /// Whether any family name in the first author list appears in the second.
    static func authorsOverlap(_ first: String, _ second: String) -> Bool {
        let families = Set(familyNames(first))
        let other = Set(words(second))
        return !families.isEmpty && !families.isDisjoint(with: other)
    }

    /// Family names from "Rid, Thomas; Buchanan, Ben" or "Thomas Rid and Ben Buchanan".
    static func familyNames(_ authors: String) -> [String] {
        authors.components(separatedBy: CharacterSet(charactersIn: ";&"))
            .flatMap { $0.components(separatedBy: " and ") }
            .compactMap { name -> String? in
                let trimmed = name.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { return nil }
                let family = trimmed.contains(",") ? String(trimmed.prefix { $0 != "," }) : trimmed.split(separator: " ").last.map(String.init) ?? ""
                return words(family).last
            }
    }

    static func words(_ text: String) -> [String] {
        Normalized(text).padded.split(separator: " ").map(String.init).filter { !["the", "a", "an"].contains($0) }
    }

    private static let downloadTagPattern =
        #"z-?lib(rary)?\.|libgen|\bb-ok\b|\bepub(\.pub)?\b|\(retail\)|\[ebook\]|\bwww\.|annas?-archive"#
}
