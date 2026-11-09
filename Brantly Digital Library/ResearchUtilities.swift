import AppKit
import UniformTypeIdentifiers

enum ResearchUtilities {
    static func duplicateIDs(_ books: [Book]) -> Set<UUID> {
        var groups: [String: [UUID]] = [:]
        for book in books {
            var keys: [String] = []
            if let doi = CrossrefService.normalizedDOI(book.research.doi) { keys.append("doi:" + doi.lowercased()) }
            if let isbn = BookMetadataService.normalizedISBN(book.isbn ?? "") { keys.append("isbn:" + isbn) }
            let title = book.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !title.isEmpty { keys.append("title:" + title + "|" + book.author.lowercased()) }
            for key in keys { groups[key, default: []].append(book.id) }
        }
        return Set(groups.values.filter { $0.count > 1 }.flatMap { $0 })
    }

    struct DuplicateGroup: Identifiable {
        var id: UUID { books[0].id }
        var books: [Book]
        var reasons: [String]
    }

    /// Groups records connected by a shared DOI, ISBN, title and author, or identical file
    /// contents. Records linked through different keys end up in one group.
    static func duplicateGroups(_ books: [Book], fileHashes: [UUID: String]) -> [DuplicateGroup] {
        var parent = Dictionary(uniqueKeysWithValues: books.map { ($0.id, $0.id) })
        func root(_ id: UUID) -> UUID {
            var id = id
            while let next = parent[id], next != id { id = next }
            return id
        }
        var firstByKey: [String: UUID] = [:]
        var reasonsByKey: [String: String] = [:]
        for book in books {
            var keys: [(String, String)] = []
            if let doi = CrossrefService.normalizedDOI(book.research.doi) { keys.append(("doi:" + doi.lowercased(), "Same DOI")) }
            if let isbn = BookMetadataService.normalizedISBN(book.isbn ?? "") { keys.append(("isbn:" + isbn, "Same ISBN")) }
            let title = book.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !title.isEmpty { keys.append(("title:" + title + "|" + book.author.lowercased(), "Same title and author")) }
            if let hash = fileHashes[book.id] { keys.append(("file:" + hash, "Identical file")) }
            for (key, reason) in keys {
                reasonsByKey[key] = reason
                if let first = firstByKey[key] { parent[root(book.id)] = root(first) } else { firstByKey[key] = book.id }
            }
        }
        var members: [UUID: [Book]] = [:]
        for book in books { members[root(book.id), default: []].append(book) }
        return members.values.filter { $0.count > 1 }.map { group in
            // A key explains the group if more than one member shares it.
            var counts: [String: Int] = [:]
            for book in group {
                let keys = [CrossrefService.normalizedDOI(book.research.doi).map { "doi:" + $0.lowercased() },
                            BookMetadataService.normalizedISBN(book.isbn ?? "").map { "isbn:" + $0 },
                            "title:" + book.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() + "|" + book.author.lowercased(),
                            fileHashes[book.id].map { "file:" + $0 }].compactMap { $0 }
                for key in keys { counts[key, default: 0] += 1 }
            }
            let reasons = Set(counts.filter { $0.value > 1 }.compactMap { reasonsByKey[$0.key] }).sorted()
            return DuplicateGroup(books: group.sorted { completeness($0) > completeness($1) }, reasons: reasons)
        }
        .sorted { $0.books[0].title.localizedStandardCompare($1.books[0].title) == .orderedAscending }
    }

    /// Counts filled citation fields; the most complete record is suggested as the one to keep.
    static func completeness(_ book: Book) -> Int {
        let r = book.research
        return ([book.publisher, book.isbn, book.publicationDateText, book.publicationPlace, book.description]
            .filter { !($0?.isEmpty ?? true) }.count) +
            [r.doi, r.container, r.volume, r.issue, r.pages, r.editors, r.issn, r.url, r.notes, r.findings]
            .filter { !$0.isEmpty }.count + book.tags.count + r.projects.count + (book.coverData == nil ? 0 : 1)
    }

    /// Identity keys used to recognize the same work: DOI, ISBN, and title with author.
    static func identityKeys(_ book: Book) -> [String] {
        var keys: [String] = []
        if let doi = CrossrefService.normalizedDOI(book.research.doi) { keys.append("doi:" + doi.lowercased()) }
        if let isbn = BookMetadataService.normalizedISBN(book.isbn ?? "") { keys.append("isbn:" + isbn) }
        let title = book.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !title.isEmpty, title != "untitled" { keys.append("title:" + title + "|" + book.author.lowercased()) }
        return keys
    }

    static func isPossibleDuplicate(_ a: Book, _ b: Book) -> Bool {
        if let doi = CrossrefService.normalizedDOI(a.research.doi),
           let other = CrossrefService.normalizedDOI(b.research.doi), doi.lowercased() == other.lowercased() { return true }
        if let isbn = BookMetadataService.normalizedISBN(a.isbn ?? ""),
           isbn == BookMetadataService.normalizedISBN(b.isbn ?? "") { return true }
        let title = a.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return !title.isEmpty && title.localizedCaseInsensitiveCompare(b.title) == .orderedSame &&
            a.author.localizedCaseInsensitiveCompare(b.author) == .orderedSame
    }

    static func merge(_ primary: Book, others: [Book]) -> Book {
        var result = primary
        for other in others {
            result.tags = Array(Set(result.tags + other.tags)).sorted()
            for (project, status) in other.research.projects where result.research.projects[project] == nil {
                result.research.projects[project] = status
            }
            for path in [\Book.publisher, \.isbn, \.publicationDateText, \.publicationPlace, \.description, \.series] {
                if result[keyPath: path]?.isEmpty ?? true { result[keyPath: path] = other[keyPath: path] }
            }
            if result.coverData == nil { result.coverData = other.coverData }
            for path in [\ResearchMetadata.doi, \.container, \.volume, \.issue, \.pages, \.edition, \.editors,
                         \.issn, \.url, \.institution, \.thesisType, \.reportNumber, \.accessed, \.pmid, \.arxivID, \.citationKey] {
                if result.research[keyPath: path].isEmpty { result.research[keyPath: path] = other.research[keyPath: path] }
            }
            for path in [\ResearchMetadata.notes, \.question, \.framework, \.methods, \.population, \.findings, \.limitations, \.interpretation, \.evidencePage] {
                let extra = other.research[keyPath: path]
                if !extra.isEmpty && result.research[keyPath: path] != extra {
                    if result.research[keyPath: path].isEmpty { result.research[keyPath: path] = extra }
                    else { result.research[keyPath: path] += "\n\nFrom \(other.title):\n" + extra }
                }
            }
            var files = other.alternateDocuments
            if other.hasFile {
                if !result.hasFile {
                    // A reference-only record adopts the duplicate's file as its main file.
                    result.filePath = other.filePath
                    result.format = other.format
                    result.fileSize = other.fileSize
                } else {
                    files.insert(AlternateDocument(id: other.id, title: other.title,
                                                   filename: URL(fileURLWithPath: other.filePath).lastPathComponent, format: other.format), at: 0)
                }
            }
            for file in files where !result.alternateDocuments.contains(where: { $0.id == file.id }) {
                result.alternateDocuments.append(file)
            }
        }
        return result
    }

    static func bibTeX(_ book: Book) -> String {
        func escape(_ text: String) -> String {
            var output = ""
            for character in text {
                switch character {
                case "\\": output += "\\textbackslash{}"
                case "{", "}", "&", "%", "$", "#", "_": output += "\\" + String(character)
                case "~": output += "\\textasciitilde{}"
                case "^": output += "\\textasciicircum{}"
                case "\n", "\r": output += " "
                default: output.append(character)
                }
            }
            return output
        }
        func verbatim(_ text: String) -> String {
            text.filter { !"{}\n\r".contains($0) }.trimmingCharacters(in: .whitespaces)
        }
        let research = book.research
        let institution = research.institution.isEmpty ? (book.publisher ?? "") : research.institution
        // Organizations are wrapped in an extra brace pair so BibTeX does not split them into names.
        func names(_ list: String) -> String {
            PersonName.parse(list).map { $0.isOrganization ? "{" + escape($0.family) + "}" : escape($0.inverted) }
                .joined(separator: " and ")
        }
        let kind: String
        var fields: [(String, String)] = [("title", escape(book.title))]
        if book.author.lowercased() != "unknown author" { fields.append(("author", names(book.author))) }
        switch research.kind {
        case .book:
            kind = "book"
            fields += [("editor", names(research.editors)), ("publisher", escape(book.publisher ?? "")),
                       ("address", escape(book.publicationPlace ?? "")), ("edition", escape(research.edition)),
                       ("volume", escape(research.volume)), ("series", escape(book.series ?? "")),
                       ("isbn", escape(book.isbn ?? ""))]
        case .chapter:
            kind = "incollection"
            fields += [("booktitle", escape(research.container)), ("editor", names(research.editors)),
                       ("publisher", escape(book.publisher ?? "")), ("address", escape(book.publicationPlace ?? "")),
                       ("edition", escape(research.edition)), ("isbn", escape(book.isbn ?? ""))]
        case .article:
            kind = "article"
            fields += [("journal", escape(research.container)), ("volume", escape(research.volume)),
                       ("number", escape(research.issue)), ("issn", escape(research.issn))]
        case .thesis:
            kind = research.thesisType.localizedCaseInsensitiveContains("master") ? "mastersthesis" : "phdthesis"
            fields += [("school", escape(institution)), ("type", escape(research.thesisType)),
                       ("address", escape(book.publicationPlace ?? ""))]
        case .report:
            kind = "techreport"
            fields += [("institution", escape(institution)), ("number", escape(research.reportNumber)),
                       ("address", escape(book.publicationPlace ?? ""))]
        case .conference:
            kind = "inproceedings"
            fields += [("booktitle", escape(research.container)), ("editor", names(research.editors)),
                       ("publisher", escape(book.publisher ?? "")), ("address", escape(book.publicationPlace ?? ""))]
        case .newspaper, .magazine:
            // biblatex reads these as articles; entrysubtype keeps the distinction.
            kind = "article"
            fields += [("journal", escape(research.container)), ("volume", escape(research.volume)),
                       ("number", escape(research.issue)), ("entrysubtype", research.kind == .newspaper ? "newspaper" : "magazine")]
        case .preprint:
            kind = "misc"
            fields += [("howpublished", escape(research.container)), ("note", "Preprint")]
        case .webpage:
            kind = "misc"
            fields += [("howpublished", escape(research.container))]
        }
        fields += [("pages", escape(research.pages).replacingOccurrences(of: "–", with: "--")),
                   // DOI and URL are read verbatim by BibTeX packages; only strip characters that end the field.
                   ("doi", verbatim(research.doi)), ("url", verbatim(research.url)), ("urldate", verbatim(research.accessed))]
        if !research.arxivID.isEmpty {
            fields += [("eprint", verbatim(research.arxivID)), ("archiveprefix", "arXiv")]
        }
        fields += [("pmid", verbatim(research.pmid)), ("abstract", escape(book.description ?? "")),
                   ("keywords", escape(book.tags.joined(separator: ", ")))]
        if let date = book.publicationDateText, let range = date.range(of: #"\b[12]\d{3}\b"#, options: .regularExpression) {
            fields.append(("year", String(date[range])))
        }
        let key = research.citationKey.isEmpty ? "brantly" + book.id.uuidString.replacingOccurrences(of: "-", with: "") : research.citationKey
        return "@\(kind){\(key),\n" +
            fields.filter { !$0.1.isEmpty }.map { "  \($0.0) = {\($0.1)}" }.joined(separator: ",\n") + "\n}\n"
    }

    @MainActor
    static func exportBibTeX(_ books: [Book], onError: @escaping (String) -> Void) {
        save(books.map(bibTeX).joined(separator: "\n"), name: "Research citations.bib", onError: onError)
    }

    static func matrixCSV(_ books: [Book]) -> String {
        func row(_ cells: [String]) -> String {
            cells.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ",")
        }
        let header = row(["Title", "Authors", "DOI", "Question", "Framework", "Methods", "Population", "Findings", "Limitations", "Interpretation", "Supporting pages"])
        return ([header] + books.map {
            row([$0.title, $0.author, $0.research.doi, $0.research.question, $0.research.framework,
                 $0.research.methods, $0.research.population, $0.research.findings, $0.research.limitations,
                 $0.research.interpretation, $0.research.evidencePage])
        }).joined(separator: "\r\n")
    }

    @MainActor
    static func exportMatrix(_ books: [Book], onError: @escaping (String) -> Void) {
        save(matrixCSV(books), name: "Evidence matrix.csv", onError: onError)
    }

    @MainActor
    private static func save(_ text: String, name: String, onError: @escaping (String) -> Void) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [UTType(filenameExtension: URL(fileURLWithPath: name).pathExtension) ?? .plainText]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try Data(text.utf8).write(to: url, options: .atomic) }
            catch { onError(error.localizedDescription) }
        }
    }
}
