#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum CitationStyle: String, CaseIterable, Identifiable {
    // Raw values are saved in preferences; add cases rather than renaming.
    case apa = "APA 7"
    case chicago = "Chicago 17 (bibliography)"
    case mla = "MLA 9"
    case harvard = "Harvard (Cite Them Right)"
    case ieee = "IEEE"
    case vancouver = "Vancouver"
    var id: Self { self }
    var shortName: String {
        switch self {
        case .apa: "APA"
        case .chicago: "Chicago"
        case .mla: "MLA"
        case .harvard: "Harvard"
        case .ieee: "IEEE"
        case .vancouver: "Vancouver"
        }
    }
    /// Numbered styles list references in citation order instead of alphabetically.
    var isNumeric: Bool { self == .ieee || self == .vancouver }
}

/// Versioned metadata shared by the native app and the forthcoming Word add-in.
struct WordCitationPayload: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case citation, bibliography }

    static let currentSchemaVersion = 1
    #if os(macOS)
    static let pasteboardType = NSPasteboard.PasteboardType("dev.brantly.digital-library.word-citation+json")
    #endif
    private static let tagPrefix = "brantly-citation:"

    var schemaVersion = currentSchemaVersion
    var kind: Kind
    var sourceIDs: [UUID]
    var style: String
    var locator: String?
    var renderedText: String

    var encodedData: Data? { try? Self.makeEncoder().encode(self) }

    /// A compact, URL-safe value suitable for Word's hidden content-control tag.
    var contentControlTag: String? {
        let tag = Tag(version: schemaVersion, kind: kind, sourceIDs: sourceIDs, style: style, locator: locator)
        guard let data = try? Self.makeEncoder().encode(tag) else { return nil }
        let encoded = data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return Self.tagPrefix + encoded
    }

    static func decodeContentControlTag(_ value: String) -> WordCitationPayload? {
        guard value.hasPrefix(tagPrefix) else { return nil }
        var encoded = String(value.dropFirst(tagPrefix.count))
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        guard let data = Data(base64Encoded: encoded),
              let tag = try? JSONDecoder().decode(Tag.self, from: data) else { return nil }
        return WordCitationPayload(
            schemaVersion: tag.version,
            kind: tag.kind,
            sourceIDs: tag.sourceIDs,
            style: tag.style,
            locator: tag.locator,
            renderedText: ""
        )
    }

    private struct Tag: Codable {
        var version: Int
        var kind: Kind
        var sourceIDs: [UUID]
        var style: String
        var locator: String?
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

@MainActor
enum WordCitationExchange {
    static var latest: WordCitationPayload?
}

/// Formats reference-list entries. Titles are used exactly as entered; APA expects sentence
/// case for article and book titles, so review capitalization before submitting.
enum CitationFormatter {
    /// A run of citation text; italic runs become *emphasis* in Markdown and italics in RTF.
    struct Segment: Equatable {
        var text: String
        var italic = false
    }

    // MARK: Output forms

    static func plainText(_ book: Book, style: CitationStyle) -> String {
        segments(book, style: style).map(\.text).joined()
    }

    static func markdown(_ book: Book, style: CitationStyle) -> String {
        segments(book, style: style).map { $0.italic ? "*" + $0.text + "*" : $0.text }.joined()
    }

    /// Entries sorted the way both styles order a reference list: by first author, then title.
    static func sortedForBibliography(_ books: [Book]) -> [Book] {
        books.sorted {
            let a = sortKey($0), b = sortKey($1)
            return a.localizedStandardCompare(b) == .orderedAscending
        }
    }

    /// Copies a citation or bibliography as rich text (italics, hanging indent) and plain text.
    /// Reference-list entries: alphabetical for author-date styles; for IEEE and Vancouver,
    /// numbered in the order given (the order the sources are cited).
    static func bibliography(_ books: [Book], style: CitationStyle) -> [[Segment]] {
        let ordered = style.isNumeric || books.count == 1 ? books : sortedForBibliography(books)
        return ordered.enumerated().map { index, book in
            let entry = segments(book, style: style)
            guard style.isNumeric, books.count > 1 else { return entry }
            return [Segment(text: style == .ieee ? "[\(index + 1)] " : "\(index + 1). ")] + entry
        }
    }

    static func bibliographyMarkdown(_ books: [Book], style: CitationStyle) -> String {
        bibliography(books, style: style).map { $0.map { $0.italic ? "*" + $0.text + "*" : $0.text }.joined() }
            .joined(separator: "\n\n")
    }

    static func copy(_ books: [Book], style: CitationStyle) {
        let entries = bibliography(books, style: style)
        let plain = entries.map { $0.map(\.text).joined() }.joined(separator: "\n\n")
        let rich = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.headIndent = 36
        paragraph.firstLineHeadIndent = 0
        paragraph.paragraphSpacing = 12
        let body = PlatformFont(name: "Times New Roman", size: 12) ?? PlatformFont.systemFont(ofSize: 12)
        let italic = body.italicVariant
        for (index, entry) in entries.enumerated() {
            for segment in entry {
                rich.append(NSAttributedString(string: segment.text, attributes: [
                    .font: segment.italic ? italic : body, .paragraphStyle: paragraph]))
            }
            if index < entries.count - 1 { rich.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: paragraph])) }
        }
        let range = NSRange(location: 0, length: rich.length)
        #if os(macOS)
        let rtf = rich.rtf(from: range, documentAttributes: [:])
        #else
        let rtf = try? rich.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        #endif
        Clipboard.copy(plain, rtf: rtf)
    }

    // MARK: Building entries

    static func segments(_ book: Book, style: CitationStyle) -> [Segment] {
        let entry: [Segment]
        switch style {
        case .apa: entry = apa(book)
        case .chicago: entry = chicago(book)
        case .mla: entry = mla(book)
        case .harvard: entry = harvard(book)
        case .ieee: entry = ieee(book)
        case .vancouver: entry = vancouver(book)
        }
        // Merge adjacent runs and collapse doubled spaces from empty fields.
        var merged: [Segment] = []
        for segment in entry where !segment.text.isEmpty {
            if let last = merged.last, last.italic == segment.italic {
                merged[merged.count - 1].text += segment.text
            } else {
                merged.append(segment)
            }
        }
        for index in merged.indices {
            merged[index].text = merged[index].text.replacingOccurrences(of: "  ", with: " ")
        }
        return merged
    }

    static func authors(_ book: Book) -> [PersonName] {
        book.author.trimmingCharacters(in: .whitespaces).localizedCaseInsensitiveCompare("Unknown author") == .orderedSame
            ? [] : PersonName.parse(book.author)
    }

    private static func sortKey(_ book: Book) -> String {
        let first = authors(book).first ?? PersonName.parse(book.research.editors).first
        return (first?.family ?? book.title) + " " + (first?.given ?? "") + " " + book.title
    }

    static func year(_ book: Book) -> String? {
        if let text = book.publicationDateText, let range = text.range(of: #"\b[12]\d{3}\b"#, options: .regularExpression) {
            return String(text[range])
        }
        return book.publicationDate.map { String(Calendar(identifier: .gregorian).component(.year, from: $0)) }
    }

    enum DateOrder { case yearFirst, monthFirst, dayFirst }

    /// A month-precision date in words, or nil when only a year is known.
    /// yearFirst: "2021, March 5" (APA); monthFirst: "March 5, 2021" (Chicago); dayFirst: "5 March 2021".
    static func longDate(_ book: Book, order: DateOrder, abbreviated: Bool = false) -> String? {
        guard let key = BookSorter.publicationSortText(book) else { return nil }
        return longDate(fromSortKey: key, order: order, abbreviated: abbreviated)
    }

    static func longDate(fromSortKey key: String, order: DateOrder, abbreviated: Bool = false) -> String? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, parts[1] > 0 else { return nil }
        let symbols = abbreviated ? DateFormatter().shortMonthSymbols ?? [] : DateFormatter().monthSymbols ?? []
        guard parts[1] <= symbols.count else { return nil }
        let month = symbols[parts[1] - 1] + (abbreviated && parts[1] != 5 ? "." : "")
        let day = parts[2] > 0 ? parts[2] : nil
        switch order {
        case .yearFirst: return "\(parts[0]), \(month)" + (day.map { " \($0)" } ?? "")
        case .monthFirst: return month + (day.map { " \($0)," } ?? "") + " \(parts[0])"
        case .dayFirst: return (day.map { "\($0) " } ?? "") + month + " \(parts[0])"
        }
    }

    /// Access dates are stored as typed ("2026-11-05"); styles spell them out.
    static func formattedAccessDate(_ text: String, order: DateOrder = .monthFirst, abbreviated: Bool = false) -> String? {
        var probe = Book(title: "", author: "", format: .pdf, filePath: "", fileSize: 0, addedDate: Date())
        probe.publicationDateText = text
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return longDate(probe, order: order, abbreviated: abbreviated) ?? text.trimmingCharacters(in: .whitespaces)
    }

    static func doiOrURL(_ book: Book) -> String {
        if let doi = CrossrefService.normalizedDOI(book.research.doi) { return "https://doi.org/" + doi }
        return book.research.url.trimmingCharacters(in: .whitespaces)
    }

    static func pages(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "--", with: "–")
            .replacingOccurrences(of: "-", with: "–")
    }

    /// "2" → "2nd"; text that already reads like an edition is kept.
    static func ordinalEdition(_ edition: String) -> String {
        let trimmed = edition.trimmingCharacters(in: .whitespaces)
        guard let number = Int(trimmed) else {
            return trimmed.replacingOccurrences(of: #"\s*(ed\.?|edition)$"#, with: "", options: [.regularExpression, .caseInsensitive])
        }
        let suffix: String
        switch (number % 10, number % 100) {
        case (_, 11...13): suffix = "th"
        case (1, _): suffix = "st"
        case (2, _): suffix = "nd"
        case (3, _): suffix = "rd"
        default: suffix = "th"
        }
        return "\(number)\(suffix)"
    }

    static func endsWithPunctuation(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespaces).last else { return false }
        return ".?!".contains(last)
    }

    static func sentence(_ text: String) -> String {
        endsWithPunctuation(text) ? text : text + "."
    }

    // MARK: APA 7

    /// "Jane Marie" → "J. M."; "Jean-Paul" → "J.-P."
    static func initials(_ given: String) -> String {
        given.split(separator: " ").map { part in
            // Strip existing periods so "K." stays "K." rather than "K..".
            part.split(separator: "-").compactMap { $0.first(where: { $0 != "." }).map { String($0) + "." } }.joined(separator: "-")
        }.joined(separator: " ")
    }

    private static func apaName(_ person: PersonName) -> String {
        person.isOrganization ? person.family : person.family + ", " + initials(person.given)
    }

    /// Editors in a chapter's "In …" clause use initials before the family name.
    private static func apaEditorName(_ person: PersonName) -> String {
        person.isOrganization ? person.family : initials(person.given) + " " + person.family
    }

    static func apaAuthorList(_ people: [PersonName]) -> String {
        let names = people.map { apaName($0) }
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return names[0] + ", & " + names[1]
        case 3...20: return names.dropLast().joined(separator: ", ") + ", & " + names[names.count - 1]
        default: return names.prefix(19).joined(separator: ", ") + ", . . . " + names[names.count - 1]
        }
    }

    private static func apa(_ book: Book) -> [Segment] {
        let r = book.research
        let people = authors(book)
        let editors = PersonName.parse(r.editors)
        // Newspapers, magazines and web pages give the full date: (2021, March 5).
        let fullDate = [.newspaper, .magazine, .webpage].contains(r.kind)
        let dateText = (fullDate ? longDate(book, order: .yearFirst) : nil) ?? year(book) ?? "n.d."
        let date = Segment(text: "(" + dateText + "). ")
        let title = book.title.trimmingCharacters(in: .whitespaces)
        let edition = r.edition.isEmpty ? "" : "\(ordinalEdition(r.edition)) ed."
        let publisher = (book.publisher ?? "").trimmingCharacters(in: .whitespaces)

        // Title element, then the source it appears in.
        var titlePart: [Segment] = []
        var source: [Segment] = []
        switch r.kind {
        case .article, .magazine:
            titlePart = [Segment(text: sentence(title) + " ")]
            if !r.container.isEmpty {
                source.append(Segment(text: r.container, italic: true))
                if !r.volume.isEmpty {
                    source += [Segment(text: ", "), Segment(text: r.volume, italic: true)]
                }
                if !r.issue.isEmpty { source.append(Segment(text: "(\(r.issue))")) }
                if !r.pages.isEmpty { source.append(Segment(text: ", " + pages(r.pages))) }
                source.append(Segment(text: ". "))
            }
        case .newspaper:
            titlePart = [Segment(text: sentence(title) + " ")]
            if !r.container.isEmpty { source += [Segment(text: r.container, italic: true), Segment(text: ". ")] }
        case .webpage:
            titlePart = [Segment(text: title, italic: true), Segment(text: ". ")]
            // The site name is omitted when it is also the author.
            if !r.container.isEmpty, !people.contains(where: { $0.inverted.localizedCaseInsensitiveCompare(r.container) == .orderedSame }) {
                source.append(Segment(text: sentence(r.container) + " "))
            }
        case .preprint:
            titlePart = [Segment(text: title, italic: true), Segment(text: " [Preprint]. ")]
            if !r.container.isEmpty { source.append(Segment(text: sentence(r.container) + " ")) }
        case .chapter, .conference:
            titlePart = [Segment(text: sentence(title) + " ")]
            var clause = "In "
            if !editors.isEmpty {
                let names = editors.map { apaEditorName($0) }
                let list = names.count <= 2 ? names.joined(separator: " & ")
                    : names.dropLast().joined(separator: ", ") + ", & " + names[names.count - 1]
                clause += list + (editors.count == 1 ? " (Ed.), " : " (Eds.), ")
            }
            source.append(Segment(text: clause))
            source.append(Segment(text: r.container.isEmpty ? (r.kind == .conference ? "[Proceedings title]" : "[Book title]") : r.container, italic: true))
            let details = [edition, r.pages.isEmpty ? "" : "pp. " + pages(r.pages)].filter { !$0.isEmpty }
            source.append(Segment(text: (details.isEmpty ? "" : " (" + details.joined(separator: ", ") + ")") + ". "))
            if !publisher.isEmpty { source.append(Segment(text: sentence(publisher) + " ")) }
        case .book:
            titlePart = [Segment(text: title, italic: true),
                         Segment(text: (edition.isEmpty ? "" : " (\(edition))") + ". ")]
            if !publisher.isEmpty { source.append(Segment(text: sentence(publisher) + " ")) }
        case .thesis:
            let degree = r.thesisType.localizedCaseInsensitiveContains("master") ? "Master’s thesis" : "Doctoral dissertation"
            let school = r.institution.isEmpty ? publisher : r.institution
            titlePart = [Segment(text: title, italic: true),
                         Segment(text: " [" + degree + (school.isEmpty ? "" : ", " + school) + "]. ")]
        case .report:
            titlePart = [Segment(text: title, italic: true),
                         Segment(text: (r.reportNumber.isEmpty ? "" : " (Report No. \(r.reportNumber))") + ". ")]
            // APA omits the publisher when it is also the author.
            let issuer = r.institution.isEmpty ? publisher : r.institution
            if !issuer.isEmpty, !people.contains(where: { $0.inverted.localizedCaseInsensitiveCompare(issuer) == .orderedSame }) {
                source.append(Segment(text: sentence(issuer) + " "))
            }
        }

        var out: [Segment]
        if !people.isEmpty {
            out = [Segment(text: sentence(apaAuthorList(people)) + " "), date] + titlePart
        } else if r.kind == .book, !editors.isEmpty {
            // An edited book without authors lists its editors in the author position.
            out = [Segment(text: apaAuthorList(editors) + (editors.count == 1 ? " (Ed.). " : " (Eds.). ")), date] + titlePart
        } else {
            // With no author, the title moves to the author position, before the date.
            out = titlePart + [date]
        }
        out += source
        let link = doiOrURL(book)
        if !link.isEmpty { out.append(Segment(text: link)) }
        return trimmed(out)
    }

    // MARK: Chicago 17 (notes and bibliography)

    static func chicagoAuthorList(_ people: [PersonName]) -> String {
        // The first name is inverted; later names read naturally. More than ten: first seven, et al.
        let shown = people.count > 10 ? Array(people.prefix(7)) : people
        let names = shown.enumerated().map { index, person in
            person.isOrganization ? person.family
                : index == 0 ? person.inverted : person.given + " " + person.family
        }
        var text: String
        switch names.count {
        case 0: return ""
        case 1: text = names[0]
        case 2: text = names[0] + ", and " + names[1]
        default: text = names.dropLast().joined(separator: ", ") + ", and " + names[names.count - 1]
        }
        if people.count > 10 { text = names.joined(separator: ", ") + ", et al" }
        return text
    }

    private static func chicagoEditorsClause(_ editors: [PersonName]) -> String {
        let names = editors.map { $0.isOrganization ? $0.family : $0.given + " " + $0.family }
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return names[0] + " and " + names[1]
        default: return names.dropLast().joined(separator: ", ") + ", and " + names[names.count - 1]
        }
    }

    private static func chicago(_ book: Book) -> [Segment] {
        let r = book.research
        let people = authors(book)
        let editors = PersonName.parse(r.editors)
        let published = year(book) ?? "n.d."
        let title = book.title.trimmingCharacters(in: .whitespaces)
        let place = (book.publicationPlace ?? "").trimmingCharacters(in: .whitespaces)
        let publisher = (book.publisher ?? "").trimmingCharacters(in: .whitespaces)
        let edition = r.edition.isEmpty ? "" : "\(ordinalEdition(r.edition)) ed. "
        func imprint(_ issuer: String) -> String {
            let parts = [place.isEmpty ? "" : place + ":", issuer].filter { !$0.isEmpty }.joined(separator: " ")
            return (parts.isEmpty ? "" : parts + ", ") + published + ". "
        }
        var out: [Segment] = []
        if !people.isEmpty {
            out.append(Segment(text: sentence(chicagoAuthorList(people)) + " "))
        } else if r.kind == .book, !editors.isEmpty {
            out.append(Segment(text: chicagoAuthorList(editors) + (editors.count == 1 ? ", ed. " : ", eds. ")))
        }

        switch r.kind {
        case .newspaper, .magazine:
            out.append(Segment(text: "“" + sentence(title) + "” "))
            out.append(Segment(text: r.container.isEmpty ? "[Publication]" : r.container, italic: true))
            out.append(Segment(text: ", " + (longDate(book, order: .monthFirst) ?? published) + ". "))
        case .webpage:
            out.append(Segment(text: "“" + sentence(title) + "” "))
            if !r.container.isEmpty { out.append(Segment(text: sentence(r.container) + " ")) }
            if let date = longDate(book, order: .monthFirst) {
                out.append(Segment(text: date + ". "))
            } else if let accessed = formattedAccessDate(r.accessed) {
                out.append(Segment(text: "Accessed " + accessed + ". "))
            }
        case .preprint:
            out.append(Segment(text: "“" + sentence(title) + "” "))
            out.append(Segment(text: (r.container.isEmpty ? "" : r.container + ", ") + published + ". Preprint. "))
        case .article:
            out.append(Segment(text: "“" + sentence(title) + "” "))
            out.append(Segment(text: r.container, italic: true))
            var details = r.volume.isEmpty ? "" : " " + r.volume
            if !r.issue.isEmpty { details += ", no. " + r.issue }
            details += " (" + published + ")"
            if !r.pages.isEmpty { details += ": " + pages(r.pages) }
            out.append(Segment(text: details + ". "))
        case .chapter, .conference:
            out.append(Segment(text: "“" + sentence(title) + "” In "))
            out.append(Segment(text: r.container.isEmpty ? (r.kind == .conference ? "[Proceedings title]" : "[Book title]") : r.container, italic: true))
            if !editors.isEmpty { out.append(Segment(text: ", edited by " + chicagoEditorsClause(editors))) }
            if !r.pages.isEmpty { out.append(Segment(text: ", " + pages(r.pages))) }
            out.append(Segment(text: ". " + edition + imprint(publisher)))
        case .book:
            out.append(Segment(text: title, italic: true))
            out.append(Segment(text: ". "))
            if !people.isEmpty, !editors.isEmpty { out.append(Segment(text: "Edited by " + chicagoEditorsClause(editors) + ". ")) }
            out.append(Segment(text: edition + imprint(publisher)))
        case .thesis:
            let degree = r.thesisType.localizedCaseInsensitiveContains("master") ? "Master’s thesis" : "PhD diss."
            let school = r.institution.isEmpty ? publisher : r.institution
            out.append(Segment(text: "“" + sentence(title) + "” " + degree + (school.isEmpty ? "" : ", " + school) + ", " + published + ". "))
        case .report:
            out.append(Segment(text: title, italic: true))
            out.append(Segment(text: ". " + (r.reportNumber.isEmpty ? "" : "Report no. \(r.reportNumber). ")))
            out.append(Segment(text: imprint(r.institution.isEmpty ? publisher : r.institution)))
        }
        let link = doiOrURL(book)
        if !link.isEmpty { out.append(Segment(text: link + ".")) }
        return trimmed(out)
    }

    static func trimmed(_ segments: [Segment]) -> [Segment] {
        var result = segments
        while let last = result.last, last.text.trimmingCharacters(in: .whitespaces).isEmpty { result.removeLast() }
        if let last = result.indices.last {
            result[last].text = result[last].text.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        }
        return result
    }
}
