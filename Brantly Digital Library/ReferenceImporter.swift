import Foundation

/// A reference read from an RIS or BibTeX file, with any file links found in the record.
struct ImportedReference {
    var book: Book
    /// Paths or file URLs from RIS L1/L4 tags or BibTeX `file` fields, as written in the export.
    var fileLinks: [String] = []
}

/// Reads RIS and BibTeX exports from Zotero, Mendeley, ReadCube, EndNote and similar tools.
enum ReferenceImporter {
    static func parse(_ text: String, fileExtension: String) -> [ImportedReference] {
        switch fileExtension.lowercased() {
        case "bib", "bibtex": return parseBibTeX(text)
        case "ris": return parseRIS(text)
        default:
            // Guess from the content when the extension is unusual (e.g. .txt).
            return text.contains("TY  - ") ? parseRIS(text) : parseBibTeX(text)
        }
    }

    /// A blank reference-only record for importers to fill.
    static func emptyRecord() -> Book {
        Book(title: "", author: "", format: .pdf, filePath: "", fileSize: 0, addedDate: Date())
    }

    // MARK: RIS

    static func parseRIS(_ text: String) -> [ImportedReference] {
        var references: [ImportedReference] = []
        var fields: [(tag: String, value: String)] = []
        for rawLine in text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n") {
            let line = rawLine.replacingOccurrences(of: "\u{FEFF}", with: "")
            // "TY  - JOUR": two-character tag, two spaces, hyphen, space. Some exporters trim the trailing space.
            if line.count >= 5, let match = line.range(of: #"^([A-Z][A-Z0-9])  -( |$)"#, options: .regularExpression) {
                let tag = String(line.prefix(2))
                let value = String(line[match.upperBound...]).trimmingCharacters(in: .whitespaces)
                if tag == "TY" { fields = [] }
                if tag == "ER" {
                    if !fields.isEmpty { references.append(risRecord(fields)) }
                    fields = []
                } else {
                    fields.append((tag, value))
                }
            } else if !line.trimmingCharacters(in: .whitespaces).isEmpty, !fields.isEmpty {
                // Continuation of a wrapped value, as some exporters write long abstracts.
                fields[fields.count - 1].value += " " + line.trimmingCharacters(in: .whitespaces)
            }
        }
        return references
    }

    private static func risKind(_ type: String) -> ReferenceKind {
        switch type.uppercased() {
        case "BOOK", "EBOOK", "EDBOOK", "WHOLE": .book
        case "CHAP", "ECHAP": .chapter
        case "THES": .thesis
        case "RPRT", "GOVDOC", "STAND": .report
        case "CONF", "CPAPER": .conference
        case "UNPB", "MANSCPT": .preprint
        case "ELEC", "WEB", "BLOG": .webpage
        case "NEWS": .newspaper
        case "MGZN": .magazine
        default: .article
        }
    }

    private static func risRecord(_ fields: [(tag: String, value: String)]) -> ImportedReference {
        var book = emptyRecord()
        var authors: [String] = []
        var editors: [String] = []
        var startPage = "", endPage = ""
        var links: [String] = []
        var notes: [String] = []
        let kind = risKind(fields.first { $0.tag == "TY" }?.value ?? "")
        book.research.kind = kind
        func first(_ tags: String...) -> String? {
            for tag in tags { if let value = fields.first(where: { $0.tag == tag && !$0.value.isEmpty })?.value { return value } }
            return nil
        }
        for (tag, value) in fields where !value.isEmpty {
            switch tag {
            case "AU", "A1": authors.append(value)
            // A2/ED are secondary authors: editors of books, chapters and proceedings.
            case "A2", "ED":
                if [.chapter, .conference, .book].contains(kind) { editors.append(value) }
            case "KW": book.tags.append(value)
            case "SP": startPage = value
            case "EP": endPage = value
            case "L1", "L4": links.append(value)
            case "N1": notes.append(value)
            case "UR" where book.research.url.isEmpty: book.research.url = value
            default: break
            }
        }
        book.title = first("TI", "T1", "CT", "BT") ?? "Untitled"
        book.author = normalizedNames(authors)
        book.research.editors = normalizedNames(editors)
        // Chapters sometimes carry the book title in BT and the chapter title in TI.
        book.research.container = first("T2", "JF", "JO", "J2", "JA", kind == .chapter ? "BT" : "T3") ?? ""
        if let date = first("PY", "Y1", "DA") {
            book.publicationDateText = date.replacingOccurrences(of: "/", with: "-")
                .trimmingCharacters(in: CharacterSet(charactersIn: "-")).components(separatedBy: "-").filter { !$0.isEmpty }.joined(separator: "-")
        }
        book.research.volume = first("VL") ?? ""
        book.research.issue = first("IS", "CP") ?? ""
        book.research.pages = endPage.isEmpty ? startPage : startPage + "–" + endPage
        book.publisher = first("PB")
        book.publicationPlace = first("CY", "PP")
        book.research.edition = first("ET") ?? ""
        book.research.doi = CrossrefService.normalizedDOI(first("DO") ?? "") ?? (first("DO") ?? "")
        book.research.accessed = first("Y2") ?? ""
        book.description = first("AB", "N2")
        book.research.thesisType = kind == .thesis ? (first("M3") ?? "") : ""
        if [.thesis, .report].contains(kind) { book.research.institution = first("PB") ?? "" }
        // SN holds an ISBN, ISSN, or (for reports) a report number.
        if let serial = first("SN") {
            if let isbn = BookMetadataService.normalizedISBN(serial) { book.isbn = isbn }
            else if serial.range(of: #"^\d{4}-\d{3}[\dXx]$"#, options: .regularExpression) != nil { book.research.issn = serial }
            else if kind == .report { book.research.reportNumber = serial }
        }
        if !notes.isEmpty { book.research.notes = notes.joined(separator: "\n\n") }
        book.tags = Array(Set(book.tags)).sorted()
        return ImportedReference(book: book, fileLinks: links)
    }

    // MARK: BibTeX

    static func parseBibTeX(_ text: String) -> [ImportedReference] {
        var references: [ImportedReference] = []
        let characters = Array(text)
        var index = 0
        while index < characters.count {
            guard characters[index] == "@" else { index += 1; continue }
            var cursor = index + 1
            var type = ""
            while cursor < characters.count, characters[cursor].isLetter { type.append(characters[cursor]); cursor += 1 }
            while cursor < characters.count, characters[cursor].isWhitespace { cursor += 1 }
            // Entries are brace-delimited; BibTeX requires braces to balance inside values too.
            guard cursor < characters.count, characters[cursor] == "{" else { index = cursor; continue }
            var depth = 0, end = cursor
            while end < characters.count {
                let character = characters[end]
                if character == "\\" { end += 2; continue }
                if character == "{" { depth += 1 } else if character == "}" { depth -= 1 }
                if depth == 0 { break }
                end += 1
            }
            let body = String(characters[(cursor + 1)..<min(end, characters.count)])
            index = end + 1
            let lowered = type.lowercased()
            guard !["comment", "preamble", "string"].contains(lowered) else { continue }
            if let reference = bibRecord(type: lowered, body: body) { references.append(reference) }
        }
        return references
    }

    /// Splits "key, field = {value}, field2 = "value", year = 2020" into a key and fields.
    static func bibFields(_ body: String) -> (key: String, fields: [String: String]) {
        let characters = Array(body)
        var index = 0
        var key = ""
        while index < characters.count, characters[index] != "," { key.append(characters[index]); index += 1 }
        index += 1
        var fields: [String: String] = [:]
        while index < characters.count {
            while index < characters.count, characters[index].isWhitespace || characters[index] == "," { index += 1 }
            var name = ""
            while index < characters.count, characters[index] != "=" { name.append(characters[index]); index += 1 }
            index += 1
            var value = ""
            // A value may be several parts joined with #, each braced, quoted, or bare.
            repeat {
                while index < characters.count, characters[index].isWhitespace || characters[index] == "#" { index += 1 }
                guard index < characters.count else { break }
                if characters[index] == "{" {
                    var depth = 0
                    repeat {
                        let character = characters[index]
                        if character == "\\", index + 1 < characters.count { value.append(character); value.append(characters[index + 1]); index += 2; continue }
                        if character == "{" { depth += 1; if depth > 1 { value.append(character) } }
                        else if character == "}" { depth -= 1; if depth > 0 { value.append(character) } }
                        else { value.append(character) }
                        index += 1
                    } while index < characters.count && depth > 0
                } else if characters[index] == "\"" {
                    index += 1
                    var depth = 0
                    while index < characters.count, !(characters[index] == "\"" && depth == 0) {
                        if characters[index] == "{" { depth += 1 } else if characters[index] == "}" { depth -= 1 }
                        value.append(characters[index]); index += 1
                    }
                    index += 1
                } else {
                    while index < characters.count, characters[index] != ",", characters[index] != "#", !characters[index].isNewline {
                        value.append(characters[index]); index += 1
                    }
                }
                while index < characters.count, characters[index] == " " { index += 1 }
            } while index < characters.count && characters[index] == "#"
            let field = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !field.isEmpty { fields[field] = value.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        return (key.trimmingCharacters(in: .whitespacesAndNewlines), fields)
    }

    private static func bibKind(_ type: String, fields: [String: String]) -> ReferenceKind {
        switch type {
        case "book", "mvbook", "collection", "proceedings", "booklet": .book
        case "incollection", "inbook", "bookinbook", "suppbook": .chapter
        case "inproceedings", "conference": .conference
        case "phdthesis", "mastersthesis", "thesis": .thesis
        case "techreport", "report": .report
        case "online", "electronic", "www": .webpage
        case "unpublished": .preprint
        case "article":
            switch fields["entrysubtype"]?.lowercased() {
            case "newspaper": .newspaper
            case "magazine": .magazine
            default: .article
            }
        case "misc":
            fields["eprint"] != nil || (fields["note"] ?? "").localizedCaseInsensitiveContains("preprint") ? .preprint
                : fields["url"] != nil && fields["publisher"] == nil ? .webpage : .report
        default: .article
        }
    }

    private static func bibRecord(type: String, body: String) -> ImportedReference? {
        let (key, raw) = bibFields(body)
        guard !raw.isEmpty else { return nil }
        let fields = raw.mapValues { decodeLaTeX($0) }
        var book = emptyRecord()
        let kind = bibKind(type, fields: raw)
        book.research.kind = kind
        book.research.citationKey = key
        book.title = fields["title"] ?? "Untitled"
        book.author = bibNames(raw["author"] ?? "")
        book.research.editors = bibNames(raw["editor"] ?? "")
        book.research.container = fields["journaltitle"] ?? fields["journal"] ?? fields["booktitle"]
            ?? fields["howpublished"].flatMap { $0.hasPrefix("\\url") ? nil : $0 } ?? fields["series"] ?? ""
        if let date = fields["date"] { book.publicationDateText = date }
        else if let year = fields["year"] {
            let month = fields["month"].flatMap { monthNumber($0) }.map { String(format: "-%02d", $0) } ?? ""
            book.publicationDateText = year + month
        }
        book.research.volume = fields["volume"] ?? ""
        book.research.issue = fields["number"].flatMap { kind == .report ? nil : $0 } ?? fields["issue"] ?? ""
        book.research.pages = (fields["pages"] ?? "").replacingOccurrences(of: "--", with: "–")
        book.publisher = fields["publisher"]
        book.publicationPlace = fields["location"] ?? fields["address"]
        book.research.edition = fields["edition"] ?? ""
        book.isbn = fields["isbn"].flatMap(BookMetadataService.normalizedISBN) ?? fields["isbn"]
        book.research.issn = fields["issn"] ?? ""
        book.research.doi = raw["doi"].map { CrossrefService.normalizedDOI($0) ?? $0 } ?? ""
        book.research.url = raw["url"] ?? ""
        book.research.accessed = raw["urldate"] ?? ""
        book.research.pmid = raw["pmid"] ?? ""
        if (raw["archiveprefix"] ?? raw["eprinttype"] ?? "").lowercased() == "arxiv" || raw["arxivid"] != nil {
            book.research.arxivID = raw["eprint"] ?? raw["arxivid"] ?? ""
            if book.research.container.isEmpty { book.research.container = "arXiv" }
        }
        book.description = fields["abstract"]
        book.research.institution = fields["school"] ?? fields["institution"] ?? ""
        if kind == .thesis {
            book.research.thesisType = fields["type"] ?? (type == "mastersthesis" ? "Master's thesis" : "PhD dissertation")
        }
        if kind == .report { book.research.reportNumber = fields["number"] ?? "" }
        if let keywords = fields["keywords"] {
            book.tags = Array(Set(keywords.split(whereSeparator: { ",;".contains($0) })
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })).sorted()
        }
        if let note = fields["note"], !note.localizedCaseInsensitiveContains("preprint") { book.research.notes = note }
        return ImportedReference(book: book, fileLinks: bibFileLinks(raw["file"] ?? ""))
    }

    /// Zotero/JabRef write `file = {Description:path/to/file.pdf:application/pdf;…}`; Mendeley writes `:path:pdf`.
    static func bibFileLinks(_ value: String) -> [String] {
        value.split(separator: ";").compactMap { entry in
            let parts = entry.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            // Paths can contain ':' only as part of a URL scheme or Windows drive; take the longest middle part.
            let candidates = parts.count >= 3 ? [parts.dropFirst().dropLast().joined(separator: ":")] : parts
            return candidates.first { $0.lowercased().hasSuffix(".pdf") || $0.lowercased().hasSuffix(".epub") || $0.contains("/") }?
                .replacingOccurrences(of: "\\:", with: ":")
        }
    }

    /// "Doe, Jane and John Smith and {World Health Organization}" → "Doe, Jane; Smith, John; World Health Organization".
    static func bibNames(_ value: String) -> String {
        guard !value.isEmpty else { return "" }
        var names: [String] = []
        var depth = 0
        var current = ""
        let characters = Array(value)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "{" { depth += 1 } else if character == "}" { depth -= 1 }
            // Split on " and " only outside braces.
            if depth == 0, value.count >= index + 5,
               String(characters[index..<min(index + 5, characters.count)]).lowercased() == " and " {
                names.append(current); current = ""; index += 5; continue
            }
            current.append(character)
            index += 1
        }
        names.append(current)
        return names.compactMap { name in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.lowercased() != "others" else { return nil }
            // A fully braced name is an organization and must not be split.
            if trimmed.hasPrefix("{"), trimmed.hasSuffix("}") { return decodeLaTeX(String(trimmed.dropFirst().dropLast())) }
            return normalizedName(decodeLaTeX(trimmed))
        }.joined(separator: "; ")
    }

    /// "Jane M. Doe" → "Doe, Jane M."; "Doe, Jane" and "Doe J" (initials) stay inverted.
    nonisolated static func normalizedName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.contains(",") { return trimmed }
        let words = trimmed.split(separator: " ").map(String.init)
        guard words.count > 1, !isOrganizationName(words) else { return trimmed }
        // PubMed style "Wakefield AJ": a final all-caps token of 1–3 letters is initials.
        if let last = words.last, last.count <= 3, last == last.uppercased(), last.allSatisfy(\.isLetter) {
            let initials = last.map { "\($0)." }.joined(separator: " ")
            return words.dropLast().joined(separator: " ") + ", " + initials
        }
        // Keep particles with the family name: "Ludwig van Beethoven" → "van Beethoven, Ludwig".
        let particles: Set<String> = ["van", "von", "de", "der", "den", "du", "da", "di", "del", "della", "la", "le", "ter", "ten"]
        var familyStart = words.count - 1
        while familyStart > 1, particles.contains(words[familyStart - 1].lowercased()) { familyStart -= 1 }
        return words[familyStart...].joined(separator: " ") + ", " + words[..<familyStart].joined(separator: " ")
    }

    /// Words that mark a corporate author, which must be kept as written rather than inverted.
    nonisolated private static let organizationWords: Set<String> = [
        "organization", "organisation", "association", "institute", "institution", "university", "college",
        "ministry", "department", "agency", "council", "committee", "commission", "society", "foundation",
        "group", "bureau", "office", "center", "centre", "corporation", "company", "inc", "ltd", "board",
        "authority", "administration", "consortium", "federation", "union", "network", "programme", "program",
    ]

    nonisolated private static func isOrganizationName(_ words: [String]) -> Bool {
        words.contains { organizationWords.contains($0.lowercased().trimmingCharacters(in: .punctuationCharacters)) }
    }

    /// Normalizes author fields without treating the comma inside "Family, Given" as an author separator.
    /// Some RIS producers put several authors in one AU field, separated by semicolons or "and".
    nonisolated static func normalizedNames(_ values: [String]) -> String {
        let separators = try? NSRegularExpression(pattern: #"\s*(?:;|\r?\n|\s+and\s+)\s*"#, options: .caseInsensitive)
        let names = values.flatMap { value -> [String] in
            let range = NSRange(value.startIndex..., in: value)
            guard let separators else { return [value] }
            return separators.stringByReplacingMatches(in: value, range: range, withTemplate: "\u{001F}")
                .split(separator: "\u{001F}").map(String.init)
        }.compactMap { value -> PersonName? in
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, clean.localizedCaseInsensitiveCompare("others") != .orderedSame else { return nil }
            return PersonName.parse(normalizedName(clean)).first
        }
        return PersonName.format(names)
    }

    private static func monthNumber(_ month: String) -> Int? {
        if let number = Int(month), (1...12).contains(number) { return number }
        let names = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        return names.firstIndex(of: String(month.lowercased().prefix(3))).map { $0 + 1 }
    }

    /// Converts common LaTeX markup to plain Unicode text.
    static func decodeLaTeX(_ text: String) -> String {
        // Dotless \i and \j appear under accents ({\'\i}); treat them as plain letters first.
        var result = text.replacingOccurrences(of: #"\\([ij])(?![A-Za-z])"#, with: "$1", options: .regularExpression)
        let accents: [(String, [Character: String])] = [
            ("\"", ["a": "ä", "o": "ö", "u": "ü", "A": "Ä", "O": "Ö", "U": "Ü", "e": "ë", "i": "ï", "y": "ÿ"]),
            ("'", ["a": "á", "e": "é", "i": "í", "o": "ó", "u": "ú", "A": "Á", "E": "É", "I": "Í", "O": "Ó", "U": "Ú", "c": "ć", "n": "ń", "s": "ś", "y": "ý", "z": "ź"]),
            ("`", ["a": "à", "e": "è", "i": "ì", "o": "ò", "u": "ù", "A": "À", "E": "È"]),
            ("^", ["a": "â", "e": "ê", "i": "î", "o": "ô", "u": "û", "A": "Â", "E": "Ê", "O": "Ô"]),
            ("~", ["n": "ñ", "a": "ã", "o": "õ", "N": "Ñ"]),
            ("c", ["c": "ç", "C": "Ç", "s": "ş"]),
            ("v", ["c": "č", "s": "š", "z": "ž", "r": "ř", "e": "ě", "C": "Č", "S": "Š", "Z": "Ž"]),
        ]
        for (command, map) in accents {
            for (letter, replacement) in map {
                for pattern in ["{\\\(command){\(letter)}}", "{\\\(command)\(letter)}", "\\\(command){\(letter)}", "\\\(command)\(letter)"] {
                    // "\c c" and "\v s" need the space form as well.
                    result = result.replacingOccurrences(of: pattern, with: replacement)
                    if command.first?.isLetter == true {
                        result = result.replacingOccurrences(of: "\\\(command) \(letter)", with: replacement)
                    }
                }
            }
        }
        let symbols: [(String, String)] = [
            ("\\&", "&"), ("\\%", "%"), ("\\$", "$"), ("\\#", "#"), ("\\_", "_"), ("---", "—"), ("--", "–"),
            ("``", "“"), ("''", "”"), ("\\textendash", "–"), ("\\textemdash", "—"), ("~", " "),
        ]
        for (pattern, replacement) in symbols { result = result.replacingOccurrences(of: pattern, with: replacement) }
        // Letter commands such as \o or \ss only match as whole commands, so \LaTeX is untouched.
        let letters: [(String, String)] = [("ss", "ß"), ("o", "ø"), ("O", "Ø"), ("aa", "å"), ("AA", "Å"), ("ae", "æ"), ("l", "ł"), ("L", "Ł")]
        for (command, replacement) in letters {
            result = result.replacingOccurrences(of: "\\\\" + command + #"(\{\}|(?![A-Za-z]))"#, with: replacement, options: .regularExpression)
        }
        // Drop formatting commands like \emph{...} and \textit{...}, keeping their text.
        result = result.replacingOccurrences(of: #"\\(emph|textit|textbf|textsc|mkbibquote|mathrm|url)\s*"#, with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
        return result.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }
}
