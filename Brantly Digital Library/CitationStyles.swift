import Foundation

/// MLA 9, Harvard (Cite Them Right), IEEE and Vancouver (NLM) reference entries, and in-text
/// citations for every style. Titles are used as entered; capitalization rules differ by style.
extension CitationFormatter {
    // MARK: Shared pieces

    private static let mlaMonths = ["Jan.", "Feb.", "Mar.", "Apr.", "May", "June", "July", "Aug.", "Sept.", "Oct.", "Nov.", "Dec."]
    private static let ieeeMonths = ["Jan.", "Feb.", "Mar.", "Apr.", "May", "Jun.", "Jul.", "Aug.", "Sep.", "Oct.", "Nov.", "Dec."]
    private static let shortMonths = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// (year, month 1–12 or nil, day or nil) from the publication date.
    static func dateParts(_ book: Book) -> (year: String, month: Int?, day: Int?)? {
        guard let key = BookSorter.publicationSortText(book) else { return nil }
        let parts = key.split(separator: "-").map(String.init)
        guard parts.count == 3 else { return nil }
        let month = Int(parts[1]).flatMap { $0 > 0 ? $0 : nil }
        let day = Int(parts[2]).flatMap { $0 > 0 ? $0 : nil }
        return (parts[0], month, day)
    }

    private static func accessParts(_ text: String) -> (year: String, month: Int?, day: Int?)? {
        var probe = ReferenceImporter.emptyRecord()
        probe.publicationDateText = text
        return text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : dateParts(probe)
    }

    /// Abbreviates the second page number to the fewest digits that stay unambiguous: 101–120 → 101–20.
    static func abbreviatedPages(_ text: String, minimumDigits: Int = 2) -> String {
        let parts = text.replacingOccurrences(of: "–", with: "-").split(separator: "-", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[0].count == parts[1].count, Int(parts[0]) != nil, Int(parts[1]) != nil else {
            return pages(text)
        }
        let first = Array(parts[0]), second = Array(parts[1])
        var shared = 0
        while shared < first.count - minimumDigits, first[shared] == second[shared] { shared += 1 }
        return parts[0] + "–" + String(second[shared...])
    }

    private static func pageLabel(_ pages: String) -> String {
        pages.contains("–") || pages.contains("-") ? "pp. " : "p. "
    }

    private static func publisherOrInstitution(_ book: Book) -> String {
        let institution = book.research.institution.trimmingCharacters(in: .whitespaces)
        return institution.isEmpty ? (book.publisher ?? "").trimmingCharacters(in: .whitespaces) : institution
    }

    private static func noAuthor(_ book: Book) -> Bool { authors(book).isEmpty }

    // MARK: MLA 9

    static func mlaAuthorList(_ people: [PersonName]) -> String {
        func natural(_ person: PersonName) -> String { person.isOrganization ? person.family : person.given + " " + person.family }
        switch people.count {
        case 0: return ""
        case 1: return people[0].inverted
        case 2: return people[0].inverted + ", and " + natural(people[1])
        default: return people[0].inverted + ", et al."
        }
    }

    private static func mlaDate(_ book: Book) -> String? {
        guard let parts = dateParts(book) else { return nil }
        guard let month = parts.month else { return parts.year }
        return (parts.day.map { "\($0) " } ?? "") + mlaMonths[month - 1] + " " + parts.year
    }

    static func mla(_ book: Book) -> [Segment] {
        let r = book.research
        let people = authors(book)
        let editors = PersonName.parse(r.editors)
        let title = book.title.trimmingCharacters(in: .whitespaces)
        var out: [Segment] = []
        if !people.isEmpty { out.append(Segment(text: sentence(mlaAuthorList(people)) + " ")) }
        if r.kind.isPartOfContainer {
            out.append(Segment(text: "“" + sentence(title) + "” "))
        } else {
            out += [Segment(text: title, italic: true), Segment(text: ". ")]
        }
        // Container and its details, separated by commas, ending with a period.
        var details: [String] = []
        let date = mlaDate(book) ?? year(book)
        let publisher = publisherOrInstitution(book)
        switch r.kind {
        case .article, .magazine, .newspaper:
            if !r.container.isEmpty {
                out.append(Segment(text: r.container, italic: true))
                if !r.volume.isEmpty { details.append("vol. " + r.volume) }
                if !r.issue.isEmpty { details.append("no. " + r.issue) }
                if let date { details.append(date) }
                if !r.pages.isEmpty { details.append(pageLabel(r.pages) + abbreviatedPages(r.pages)) }
            } else if let date { details.append(date) }
        case .chapter, .conference:
            out.append(Segment(text: r.container.isEmpty ? "[Container]" : r.container, italic: true))
            if !editors.isEmpty {
                let names = editors.map { $0.isOrganization ? $0.family : $0.given + " " + $0.family }
                details.append("edited by " + (names.count > 2 ? names[0] + " et al." : names.joined(separator: " and ")))
            }
            if !r.edition.isEmpty { details.append(ordinalEdition(r.edition) + " ed.") }
            if !publisher.isEmpty { details.append(publisher) }
            if let year = year(book) { details.append(year) }
            if !r.pages.isEmpty { details.append(pageLabel(r.pages) + abbreviatedPages(r.pages)) }
        case .book, .report:
            if !r.edition.isEmpty { details.append(ordinalEdition(r.edition) + " ed.") }
            if !publisher.isEmpty { details.append(publisher) }
            if let year = year(book) { details.append(year) }
        case .thesis:
            if let year = year(book) { details.append(year) }
            let degree = r.thesisType.localizedCaseInsensitiveContains("master") ? "MA thesis" : "PhD dissertation"
            out.append(Segment(text: details.joined(separator: ", ") + (details.isEmpty ? "" : ". ")))
            details = [publisher, degree].filter { !$0.isEmpty }
        case .webpage, .preprint:
            if !r.container.isEmpty { out.append(Segment(text: r.container, italic: true)) }
            if let date { details.append(date) }
        }
        let link = doiOrURL(book)
        if !link.isEmpty { details.append(link) }
        let lead = out.last?.italic == true && !details.isEmpty ? ", " : ""
        out.append(Segment(text: lead + details.joined(separator: ", ") + (details.isEmpty && out.last?.italic == true ? ". " : details.isEmpty ? "" : ". ")))
        if r.kind == .webpage, dateParts(book)?.month == nil, let accessed = accessParts(r.accessed), let month = accessed.month {
            out.append(Segment(text: "Accessed " + (accessed.day.map { "\($0) " } ?? "") + mlaMonths[month - 1] + " " + accessed.year + "."))
        }
        return trimmed(out)
    }

    // MARK: Harvard (Cite Them Right)

    /// "Doe, J.M." — Cite Them Right writes initials without spaces.
    private static func harvardName(_ person: PersonName) -> String {
        person.isOrganization ? person.family : person.family + ", " + initials(person.given).replacingOccurrences(of: " ", with: "")
    }

    static func harvardAuthorList(_ people: [PersonName]) -> String {
        let names = people.map { harvardName($0) }
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2, 3: return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        default: return names[0] + " et al."
        }
    }

    static func harvard(_ book: Book) -> [Segment] {
        let r = book.research
        let people = authors(book)
        let editors = PersonName.parse(r.editors)
        let title = book.title.trimmingCharacters(in: .whitespaces)
        let publisher = publisherOrInstitution(book)
        let place = (book.publicationPlace ?? "").trimmingCharacters(in: .whitespaces)
        let imprint = [place, publisher].filter { !$0.isEmpty }.joined(separator: ": ")
        let date = "(" + (year(book) ?? "no date") + ") "
        var out: [Segment] = []
        if !people.isEmpty {
            out.append(Segment(text: harvardAuthorList(people) + " " + date))
        } else if r.kind == .book, !editors.isEmpty {
            out.append(Segment(text: harvardAuthorList(editors) + (editors.count == 1 ? " (ed.) " : " (eds) ") + date))
        }
        let edition = r.edition.isEmpty ? "" : ordinalEdition(r.edition) + " edn. "
        switch r.kind {
        case .article, .magazine, .newspaper:
            out.append(Segment(text: "‘" + title + "’, "))
            out.append(Segment(text: r.container.isEmpty ? "[Journal]" : r.container, italic: true))
            var details = ""
            if !r.volume.isEmpty { details += ", " + r.volume + (r.issue.isEmpty ? "" : "(\(r.issue))") }
            if r.kind != .article, let parts = dateParts(book), let month = parts.month {
                details += ", " + (parts.day.map { "\($0) " } ?? "") + (DateFormatter().monthSymbols?[month - 1] ?? "")
            }
            if !r.pages.isEmpty { details += ", " + pageLabel(r.pages) + pages(r.pages) }
            out.append(Segment(text: details + ". "))
        case .chapter, .conference:
            out.append(Segment(text: "‘" + title + "’, in "))
            if !editors.isEmpty { out.append(Segment(text: harvardAuthorList(editors) + (editors.count == 1 ? " (ed.) " : " (eds) "))) }
            out.append(Segment(text: r.container.isEmpty ? "[Book title]" : r.container, italic: true))
            out.append(Segment(text: ". " + edition + (imprint.isEmpty ? "" : imprint) + (r.pages.isEmpty ? "" : ", " + pageLabel(r.pages) + pages(r.pages)) + ". "))
        case .book:
            out += [Segment(text: title, italic: true), Segment(text: ". " + edition + (imprint.isEmpty ? "" : imprint + ". "))]
        case .thesis:
            let degree = r.thesisType.localizedCaseInsensitiveContains("master") ? "Master’s thesis" : "PhD thesis"
            out += [Segment(text: title, italic: true), Segment(text: ". " + degree + ". " + (publisher.isEmpty ? "" : publisher + ". "))]
        case .report:
            out += [Segment(text: title, italic: true),
                    Segment(text: ". " + (r.reportNumber.isEmpty ? "" : "Report \(r.reportNumber). ") + (imprint.isEmpty ? "" : imprint + ". "))]
        case .webpage:
            out += [Segment(text: title, italic: true), Segment(text: ". ")]
        case .preprint:
            out.append(Segment(text: "‘" + title + "’. "))
            if !r.container.isEmpty { out += [Segment(text: r.container, italic: true), Segment(text: " ")] }
            out.append(Segment(text: "[Preprint]. "))
        }
        if people.isEmpty, !(r.kind == .book && !editors.isEmpty) {
            // Without an author, the title leads and the year follows it.
            out.append(Segment(text: date))
        }
        let link = doiOrURL(book)
        if !link.isEmpty {
            var available = "Available at: " + link
            if [.webpage, .newspaper, .magazine].contains(r.kind) || CrossrefService.normalizedDOI(r.doi) == nil,
               let accessed = accessParts(r.accessed), let month = accessed.month {
                available += " (Accessed: " + (accessed.day.map { "\($0) " } ?? "") + (DateFormatter().monthSymbols?[month - 1] ?? "") + " " + accessed.year + ")"
            }
            out.append(Segment(text: available + "."))
        }
        return trimmed(out)
    }

    // MARK: IEEE

    /// "J. M. Doe" — initials first.
    private static func ieeeName(_ person: PersonName) -> String {
        person.isOrganization ? person.family : (initials(person.given) + " " + person.family).trimmingCharacters(in: .whitespaces)
    }

    static func ieeeAuthorList(_ people: [PersonName]) -> String {
        let names = people.map { ieeeName($0) }
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return names[0] + " and " + names[1]
        case 3...6: return names.dropLast().joined(separator: ", ") + ", and " + names[names.count - 1]
        default: return names[0] + " et al."
        }
    }

    private static func ieeeDate(_ book: Book) -> String? {
        guard let parts = dateParts(book) else { return nil }
        guard let month = parts.month else { return parts.year }
        return ieeeMonths[month - 1] + (parts.day.map { " \($0)," } ?? "") + " " + parts.year
    }

    static func ieee(_ book: Book) -> [Segment] {
        let r = book.research
        let people = authors(book)
        let editors = PersonName.parse(r.editors)
        let title = book.title.trimmingCharacters(in: .whitespaces)
        let publisher = publisherOrInstitution(book)
        let place = (book.publicationPlace ?? "").trimmingCharacters(in: .whitespaces)
        let date = ieeeDate(book) ?? year(book) ?? "n.d."
        var out: [Segment] = []
        if !people.isEmpty { out.append(Segment(text: ieeeAuthorList(people) + ", ")) }
        let doi = CrossrefService.normalizedDOI(r.doi)
        switch r.kind {
        case .article, .magazine, .newspaper:
            out.append(Segment(text: "“" + title + ",” "))
            out.append(Segment(text: r.container.isEmpty ? "[Journal]" : r.container, italic: true))
            var details: [String] = []
            if !r.volume.isEmpty { details.append("vol. " + r.volume) }
            if !r.issue.isEmpty { details.append("no. " + r.issue) }
            if !r.pages.isEmpty { details.append(pageLabel(r.pages) + pages(r.pages)) }
            details.append(date)
            out.append(Segment(text: ", " + details.joined(separator: ", ")))
        case .chapter, .conference:
            out.append(Segment(text: "“" + title + ",” in "))
            out.append(Segment(text: r.container.isEmpty ? "[Book title]" : r.container, italic: true))
            if !editors.isEmpty { out.append(Segment(text: ", " + ieeeAuthorList(editors) + (editors.count == 1 ? ", Ed." : ", Eds."))) }
            let imprint = [place, publisher].filter { !$0.isEmpty }.joined(separator: ": ")
            var tail = [imprint, year(book) ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
            if !r.pages.isEmpty { tail += ", " + pageLabel(r.pages) + pages(r.pages) }
            // "Eds." already ends with a period; otherwise IEEE separates the imprint with ". ".
            let separator = r.kind == .conference ? ", " : editors.isEmpty ? ". " : " "
            out.append(Segment(text: separator + tail))
        case .book:
            out.append(Segment(text: title, italic: true))
            let edition = r.edition.isEmpty ? "" : ", " + ordinalEdition(r.edition) + " ed"
            let imprint = [place, publisher].filter { !$0.isEmpty }.joined(separator: ": ")
            out.append(Segment(text: edition + ". " + [imprint, year(book) ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")))
        case .thesis:
            let degree = r.thesisType.localizedCaseInsensitiveContains("master") ? "M.S. thesis" : "Ph.D. dissertation"
            out.append(Segment(text: "“" + title + ",” " + [degree, publisher, place, year(book) ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")))
        case .report:
            out.append(Segment(text: "“" + title + ",” " + [publisher, place, r.reportNumber.isEmpty ? "" : "Rep. " + r.reportNumber, date]
                .filter { !$0.isEmpty }.joined(separator: ", ")))
        case .webpage:
            out.append(Segment(text: "“" + title + ".” " + (r.container.isEmpty ? "" : sentence(r.container) + " ")))
            if let accessed = accessParts(r.accessed), let month = accessed.month {
                out.append(Segment(text: "Accessed: " + ieeeMonths[month - 1] + (accessed.day.map { " \($0)," } ?? "") + " " + accessed.year + ". "))
            }
            if !r.url.isEmpty { out.append(Segment(text: "[Online]. Available: " + r.url)) }
            return trimmed(out)
        case .preprint:
            out.append(Segment(text: "“" + title + ",” "))
            if !r.arxivID.isEmpty {
                out.append(Segment(text: year(book).map { $0 + ", " } ?? ""))
                out += [Segment(text: "arXiv", italic: true), Segment(text: ":" + r.arxivID)]
            } else {
                out.append(Segment(text: [r.container, year(book) ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")))
            }
        }
        if let doi {
            out.append(Segment(text: ", doi: " + doi + "."))
        } else if !r.url.isEmpty, r.kind != .preprint || r.arxivID.isEmpty {
            out.append(Segment(text: ". [Online]. Available: " + r.url))
        } else {
            out.append(Segment(text: "."))
        }
        return trimmed(out)
    }

    // MARK: Vancouver (NLM)

    /// "Doe JM" — family name then initials without periods or spaces.
    private static func vancouverName(_ person: PersonName) -> String {
        guard !person.isOrganization else { return person.family }
        let letters = person.given.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "." })
            .compactMap(\.first).map(String.init).joined()
        return letters.isEmpty ? person.family : person.family + " " + letters
    }

    static func vancouverAuthorList(_ people: [PersonName]) -> String {
        let names = people.map { vancouverName($0) }
        return names.count > 6 ? names.prefix(6).joined(separator: ", ") + ", et al" : names.joined(separator: ", ")
    }

    static func vancouver(_ book: Book) -> [Segment] {
        let r = book.research
        let people = authors(book)
        let editors = PersonName.parse(r.editors)
        let title = book.title.trimmingCharacters(in: .whitespaces)
        let publisher = publisherOrInstitution(book)
        let place = (book.publicationPlace ?? "").trimmingCharacters(in: .whitespaces)
        let imprint = (place.isEmpty ? "" : place + ": ") + publisher
        let published = year(book) ?? "[date unknown]"
        var text = people.isEmpty ? "" : sentence(vancouverAuthorList(people)) + " "
        let pageRange = abbreviatedPages(r.pages, minimumDigits: 1).replacingOccurrences(of: "–", with: "-")
        switch r.kind {
        case .article, .magazine:
            text += sentence(title) + " " + (r.container.isEmpty ? "" : sentence(r.container) + " ") + published
            if !r.volume.isEmpty { text += ";" + r.volume + (r.issue.isEmpty ? "" : "(\(r.issue))") }
            if !r.pages.isEmpty { text += ":" + pageRange }
            text += "."
        case .newspaper:
            var date = published
            if let parts = dateParts(book), let month = parts.month {
                date = parts.year + " " + shortMonths[month - 1] + (parts.day.map { " \($0)" } ?? "")
            }
            text += sentence(title) + " " + (r.container.isEmpty ? "" : sentence(r.container) + " ") + date
                + (r.pages.isEmpty ? "" : ":" + pageRange) + "."
        case .chapter, .conference:
            text += sentence(title) + " In: "
            if !editors.isEmpty { text += vancouverAuthorList(editors) + (editors.count == 1 ? ", editor. " : ", editors. ") }
            text += (r.container.isEmpty ? "[Book title]" : sentence(r.container)) + " "
            if !r.edition.isEmpty { text += ordinalEdition(r.edition) + " ed. " }
            text += (imprint.isEmpty ? "" : imprint + "; ") + published + "."
            if !r.pages.isEmpty { text += " p. " + pageRange + "." }
        case .book:
            if people.isEmpty, !editors.isEmpty { text += vancouverAuthorList(editors) + (editors.count == 1 ? ", editor. " : ", editors. ") }
            text += sentence(title) + " "
            if !r.edition.isEmpty { text += ordinalEdition(r.edition) + " ed. " }
            text += (imprint.isEmpty ? "" : imprint + "; ") + published + "."
        case .thesis:
            let degree = r.thesisType.localizedCaseInsensitiveContains("master") ? "master's thesis" : "dissertation"
            text += title + " [" + degree + "]. " + (imprint.isEmpty ? "" : imprint + "; ") + published + "."
        case .report:
            text += sentence(title) + " " + (imprint.isEmpty ? "" : imprint + "; ") + published + "."
            if !r.reportNumber.isEmpty { text += " Report No.: " + r.reportNumber + "." }
        case .webpage, .preprint:
            text += title + (r.kind == .preprint ? " [Preprint]. " : " [Internet]. ")
            text += (r.container.isEmpty ? "" : r.container + "; ") + published
            if let accessed = accessParts(r.accessed), let month = accessed.month {
                text += " [cited " + accessed.year + " " + shortMonths[month - 1] + (accessed.day.map { " \($0)" } ?? "") + "]"
            }
            text += "."
        }
        if let doi = CrossrefService.normalizedDOI(r.doi) {
            text += " doi:" + doi
        } else if !r.url.isEmpty {
            text += " Available from: " + r.url
        }
        // Vancouver uses no italics.
        return trimmed([Segment(text: text)])
    }

    // MARK: In-text citations

    /// A parenthetical citation for one or more sources, e.g. "(Doe & Smith, 2021, p. 5; Lee, 2019)".
    /// Numbered styles use `numbers` (source ID → reference number), defaulting to the given order.
    static func inText(_ books: [Book], style: CitationStyle, page: String = "", numbers: [UUID: Int] = [:]) -> String {
        guard !books.isEmpty else { return "" }
        let locator = page.trimmingCharacters(in: .whitespaces)
        if style.isNumeric {
            let values = books.enumerated().map { numbers[$1.id] ?? $0 + 1 }
            let list = compressNumbers(values)
            if style == .ieee { return "[" + list + (locator.isEmpty ? "" : ", p. " + locator) + "]" }
            return "(" + list + (locator.isEmpty ? "" : ", p. " + locator) + ")"
        }
        let parts = books.map { book -> String in
            let name = inTextNames(book, style: style)
            let year = year(book) ?? (style == .harvard ? "no date" : "n.d.")
            switch style {
            case .mla: return name
            case .chicago: return name + " " + year
            default: return name + ", " + year
            }
        }
        // A page locator applies to a single source.
        var text = parts.joined(separator: "; ")
        if !locator.isEmpty, books.count == 1 {
            switch style {
            case .mla: text += " " + locator
            case .chicago: text += ", " + locator
            default: text += (locator.contains("–") || locator.contains("-") ? ", pp. " : ", p. ") + locator
            }
        }
        return "(" + text + ")"
    }

    /// Author names for in-text citations; untitled-author works use a shortened title.
    static func inTextNames(_ book: Book, style: CitationStyle) -> String {
        let families = authors(book).map(\.family)
        let and = style == .apa ? " & " : " and "
        switch families.count {
        case 0:
            let words = book.title.split(separator: " ").prefix(4).joined(separator: " ")
            return style == .mla || style == .chicago ? "“" + words + "”" : words
        case 1: return families[0]
        case 2: return families[0] + and + families[1]
        case 3 where style == .chicago || style == .harvard:
            return families[0] + ", " + families[1] + (style == .chicago ? ", and " : " and ") + families[2]
        default: return families[0] + " et al."
        }
    }

    /// [1, 2, 3, 5] → "1–3, 5"
    static func compressNumbers(_ values: [Int]) -> String {
        let sorted = Array(Set(values)).sorted()
        var ranges: [String] = []
        var index = 0
        while index < sorted.count {
            var end = index
            while end + 1 < sorted.count, sorted[end + 1] == sorted[end] + 1 { end += 1 }
            ranges.append(end - index >= 2 ? "\(sorted[index])–\(sorted[end])"
                          : (index...end).map { String(sorted[$0]) }.joined(separator: ", "))
            index = end + 1
        }
        return ranges.joined(separator: ", ")
    }
}
