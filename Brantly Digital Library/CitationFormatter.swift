import AppKit

enum CitationStyle: String, CaseIterable, Identifiable {
    case apa = "APA 7"
    case chicago = "Chicago 17 (bibliography)"
    var id: Self { self }
    var shortName: String { self == .apa ? "APA" : "Chicago" }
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
    static func copy(_ books: [Book], style: CitationStyle) {
        let entries = books.count == 1 ? books : sortedForBibliography(books)
        let plain = entries.map { plainText($0, style: style) }.joined(separator: "\n\n")
        let rich = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.headIndent = 36
        paragraph.firstLineHeadIndent = 0
        paragraph.paragraphSpacing = 12
        let body = NSFont(name: "Times New Roman", size: 12) ?? NSFont.systemFont(ofSize: 12)
        let italic = NSFontManager.shared.convert(body, toHaveTrait: .italicFontMask)
        for (index, book) in entries.enumerated() {
            for segment in segments(book, style: style) {
                rich.append(NSAttributedString(string: segment.text, attributes: [
                    .font: segment.italic ? italic : body, .paragraphStyle: paragraph]))
            }
            if index < entries.count - 1 { rich.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: paragraph])) }
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if let rtf = rich.rtf(from: NSRange(location: 0, length: rich.length), documentAttributes: [:]) {
            pasteboard.setData(rtf, forType: .rtf)
        }
        pasteboard.setString(plain, forType: .string)
    }

    // MARK: Building entries

    static func segments(_ book: Book, style: CitationStyle) -> [Segment] {
        let entry = style == .apa ? apa(book) : chicago(book)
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

    private static func authors(_ book: Book) -> [PersonName] {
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

    private static func doiOrURL(_ book: Book) -> String {
        if let doi = CrossrefService.normalizedDOI(book.research.doi) { return "https://doi.org/" + doi }
        return book.research.url.trimmingCharacters(in: .whitespaces)
    }

    private static func pages(_ text: String) -> String {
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

    private static func endsWithPunctuation(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespaces).last else { return false }
        return ".?!".contains(last)
    }

    private static func sentence(_ text: String) -> String {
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
        let date = Segment(text: "(" + (year(book) ?? "n.d.") + "). ")
        let title = book.title.trimmingCharacters(in: .whitespaces)
        let edition = r.edition.isEmpty ? "" : "\(ordinalEdition(r.edition)) ed."
        let publisher = (book.publisher ?? "").trimmingCharacters(in: .whitespaces)

        // Title element, then the source it appears in.
        var titlePart: [Segment] = []
        var source: [Segment] = []
        switch r.kind {
        case .article:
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
        case .chapter:
            titlePart = [Segment(text: sentence(title) + " ")]
            var clause = "In "
            if !editors.isEmpty {
                let names = editors.map { apaEditorName($0) }
                let list = names.count <= 2 ? names.joined(separator: " & ")
                    : names.dropLast().joined(separator: ", ") + ", & " + names[names.count - 1]
                clause += list + (editors.count == 1 ? " (Ed.), " : " (Eds.), ")
            }
            source.append(Segment(text: clause))
            source.append(Segment(text: r.container.isEmpty ? "[Book title]" : r.container, italic: true))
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
        case .article:
            out.append(Segment(text: "“" + sentence(title) + "” "))
            out.append(Segment(text: r.container, italic: true))
            var details = r.volume.isEmpty ? "" : " " + r.volume
            if !r.issue.isEmpty { details += ", no. " + r.issue }
            details += " (" + published + ")"
            if !r.pages.isEmpty { details += ": " + pages(r.pages) }
            out.append(Segment(text: details + ". "))
        case .chapter:
            out.append(Segment(text: "“" + sentence(title) + "” In "))
            out.append(Segment(text: r.container.isEmpty ? "[Book title]" : r.container, italic: true))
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

    private static func trimmed(_ segments: [Segment]) -> [Segment] {
        var result = segments
        while let last = result.last, last.text.trimmingCharacters(in: .whitespaces).isEmpty { result.removeLast() }
        if let last = result.indices.last {
            result[last].text = result[last].text.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        }
        return result
    }
}
