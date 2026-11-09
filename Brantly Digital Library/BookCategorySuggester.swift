import Foundation

/// Suggests a library category and fiction genre from a record's metadata.
///
/// Evidence from each source is weighted and the strongest category wins, so one stray word cannot
/// decide the result. Terms match whole words only ("novel" does not match "novelty"), and
/// "nonfiction" counts as non-fiction rather than fiction. Categories and genres the user chose
/// are never changed.
enum BookCategorySuggester {
    /// Everything the suggester can weigh. Catalog services fill in what they have.
    nonisolated struct Evidence: Sendable {
        var subjects: [String] = []
        var classifications: [String] = []
        var title: String?
        var summary: String?
        var publisher: String?
        var isbn: String?
        var series: String?
        var hasDOI = false
        var hasISSN = false
        var kind: ReferenceKind?
        var catalogHint: BookCategory?
        /// Opening-page text, used only when no metadata gives any signal.
        var localText: String?
    }

    // MARK: Applying

    /// Updates the category and genre unless the user chose them.
    /// - Parameters:
    ///   - classifications: Library of Congress or Dewey call numbers from a catalog record.
    ///   - catalogHint: A catalog service's own suggestion, used as weak evidence.
    ///   - clearingUnsupported: Marks automatic categories with no supporting metadata as Uncategorized,
    ///     which corrects records that earlier versions defaulted to Fiction.
    nonisolated static func applySuggestions(
        to book: Book, classifications: [String] = [], catalogHint: BookCategory? = nil,
        clearingUnsupported: Bool = false
    ) -> Book {
        var result = book
        if !book.categoryIsUserAssigned {
            if book.genreIsUserAssigned, book.genre != nil {
                // Choosing a fiction genre is choosing fiction.
                result.category = .fiction
            } else if let suggestion = suggest(evidence(for: book, classifications: classifications, catalogHint: catalogHint)) {
                result.category = suggestion
            } else if clearingUnsupported {
                result.category = .uncategorized
            }
        }
        if result.category == .fiction {
            if !result.genreIsUserAssigned {
                result.genre = suggestGenre(subjects: book.tags, title: book.title, summary: book.description) ?? result.genre
            }
        } else {
            // Genres describe fiction only.
            result.genre = nil
            result.genreIsUserAssigned = false
        }
        return result
    }

    nonisolated static func evidence(for book: Book, classifications: [String] = [], catalogHint: BookCategory? = nil) -> Evidence {
        Evidence(
            subjects: book.tags,
            classifications: classifications,
            title: book.title,
            summary: book.description,
            publisher: book.publisher,
            isbn: book.isbn,
            series: book.series,
            hasDOI: !book.research.doi.trimmingCharacters(in: .whitespaces).isEmpty,
            hasISSN: !book.research.issn.trimmingCharacters(in: .whitespaces).isEmpty,
            kind: book.research.kind,
            catalogHint: catalogHint
        )
    }

    // MARK: Category

    /// Catalog services call this with whatever fields their records provide.
    nonisolated static func suggest(
        subjects: [String] = [], classifications: [String] = [], title: String? = nil,
        summary: String? = nil, localText: String? = nil, publisher: String? = nil,
        isbn: String? = nil, series: String? = nil
    ) -> BookCategory? {
        suggest(Evidence(
            subjects: subjects, classifications: classifications, title: title, summary: summary,
            publisher: publisher, isbn: isbn, series: series, localText: localText
        ))
    }

    nonisolated static func suggest(_ evidence: Evidence) -> BookCategory? {
        // Journal articles, chapters, theses, reports, and papers are scholarly by type.
        if let kind = evidence.kind, ![ReferenceKind.book, .webpage, .newspaper, .magazine].contains(kind) {
            return .academic
        }
        let scores = score(evidence)
        if let best = scores.best { return best }
        if !evidence.subjects.isEmpty || !evidence.classifications.isEmpty { return .nonFiction }
        if let kind = evidence.kind, [.webpage, .newspaper, .magazine].contains(kind) { return .nonFiction }

        // Opening-page text is a last resort; it is noisier than catalog metadata.
        guard let localText = evidence.localText, !localText.isEmpty else { return nil }
        var local = Scores()
        local.add(terms(in: Normalized(String(localText.prefix(30_000)))), weight: 1)
        return local.best
    }

    /// Weighted evidence for each category, strongest sources first.
    nonisolated static func score(_ evidence: Evidence) -> Scores {
        var scores = Scores()
        // Each subject heading is read separately so "American fiction -- History and criticism"
        // counts as scholarship about fiction, not as fiction.
        for subject in evidence.subjects + evidence.classifications {
            scores.add(subjectTerms(in: subject), weight: 4)
        }
        for classification in evidence.classifications where isFictionClassification(classification) {
            scores.add([.fiction], weight: 4)
        }
        if let title = evidence.title { scores.add(terms(in: Normalized(title)), weight: 3) }
        if let summary = evidence.summary { scores.add(terms(in: Normalized(summary), includeBroadAcademic: false), weight: 1) }

        if isAcademicPublisher(evidence.publisher) {
            scores.add([.academic], weight: 3)
        } else if isAcademicISBN(evidence.isbn) {
            scores.add([.academic], weight: 2)
        }
        if evidence.hasDOI { scores.add([.academic], weight: 3) }
        if evidence.hasISSN { scores.add([.academic], weight: 2) }
        if isAcademicSeries(evidence.series) { scores.add([.academic], weight: 2) }
        if let hint = evidence.catalogHint, hint != .uncategorized { scores.add([hint], weight: 1) }
        return scores
    }

    nonisolated struct Scores: Sendable {
        private(set) var values: [BookCategory: Int] = [:]

        mutating func add(_ categories: Set<BookCategory>, weight: Int) {
            for category in categories { values[category, default: 0] += weight }
        }

        /// The highest score; ties favor the more specific category, in this order.
        var best: BookCategory? {
            var best: BookCategory?
            var bestScore = 0
            for category in [BookCategory.reference, .fiction, .academic, .nonFiction] where self[category] > bestScore {
                best = category
                bestScore = self[category]
            }
            return best
        }

        subscript(category: BookCategory) -> Int { values[category] ?? 0 }
    }

    // MARK: Terms

    private nonisolated static func subjectTerms(in subject: String) -> Set<BookCategory> {
        let text = Normalized(subject)
        if text.containsAny(criticismTerms) { return [.academic] }
        return terms(in: text)
    }

    /// Categories whose terms appear in the text as whole words.
    private nonisolated static func terms(in text: Normalized, includeBroadAcademic: Bool = true) -> Set<BookCategory> {
        var found: Set<BookCategory> = []
        var text = text
        if text.containsAny(nonFictionTerms) { found.insert(.nonFiction) }
        // "Nonfiction" must not count as "fiction".
        text.remove(["non fiction", "nonfiction"])
        if text.containsAny(referenceTerms) { found.insert(.reference) }
        if text.containsAny(fictionTerms) { found.insert(.fiction) }
        if text.containsAny(academicTerms) || (includeBroadAcademic && text.containsAny(broadAcademicTerms)) {
            found.insert(.academic)
        }
        return found
    }

    /// Dewey 8x3 (813, 823, …) is fiction in each literature; LC class PZ is juvenile fiction.
    private nonisolated static func isFictionClassification(_ value: String) -> Bool {
        let code = value.trimmingCharacters(in: .whitespaces).uppercased()
        if code.hasPrefix("PZ") { return true }
        let digits = code.prefix { $0.isNumber }
        return digits.count == 3 && digits.first == "8" && digits.last == "3"
    }

    private nonisolated static let referenceTerms = [
        "dictionary", "dictionaries", "encyclopedia", "encyclopedias", "encyclopaedia", "handbook", "handbooks",
        "manual", "atlas", "atlases", "bibliography", "bibliographies", "directory", "directories", "almanac",
        "glossary", "thesaurus", "reference work", "reference works", "companion to", "guidebook", "guidebooks"
    ]
    private nonisolated static let fictionTerms = [
        "fiction", "novel", "novels", "novella", "short stories", "poetry", "poems", "drama",
        "literary collections", "graphic novel", "graphic novels", "fairy tales", "fables"
    ]
    private nonisolated static let nonFictionTerms = [
        "nonfiction", "non fiction", "biography", "biographies", "autobiography", "memoir", "memoirs",
        "personal narratives", "true crime", "self help", "cookbook", "cookbooks", "cooking", "travel"
    ]
    /// Terms that signal scholarship wherever they appear.
    private nonisolated static let academicTerms = [
        "textbook", "textbooks", "study and teaching", "methodology", "case studies", "dissertation",
        "dissertations", "thesis", "scholarly", "peer reviewed", "monograph", "monographs", "proceedings",
        "lecture notes", "political science", "international relations", "international politics",
        "social sciences", "research methods", "criticism and interpretation", "history and criticism"
    ]
    /// Common in trade blurbs, so only counted in subjects and titles.
    private nonisolated static let broadAcademicTerms = ["academic", "research", "theory", "theories", "analysis"]
    private nonisolated static let criticismTerms = [
        "history and criticism", "criticism and interpretation", "literary criticism"
    ]

    // MARK: Publishers

    /// University presses and established scholarly publishers.
    nonisolated static func isAcademicPublisher(_ publisher: String?) -> Bool {
        guard let publisher, !publisher.isEmpty else { return false }
        let text = Normalized(publisher)
        if text.containsAny(["university press", "univ press", "universitatsverlag", "presses universitaires",
                             "university", "universite", "universidad", "universita", "universitat",
                             "college press", "academic press", "institution", "institute", "academy of sciences"]) {
            return true
        }
        return text.containsAny(academicPublishers)
    }

    private nonisolated static let academicPublishers = [
        "routledge", "taylor francis", "taylor and francis", "springer", "palgrave", "palgrave macmillan",
        "elsevier", "wiley blackwell", "blackwell", "john wiley", "wiley", "sage", "sage publications", "brill",
        "de gruyter", "bloomsbury academic", "edward elgar", "lynne rienner", "rowman littlefield",
        "rowman and littlefield", "lexington books", "polity", "mit press", "crc press", "peter lang", "ashgate",
        "emerald", "igi global", "praeger", "abc clio", "greenwood", "continuum", "hurst", "clarendon press",
        "rand", "brookings", "naval institute press", "ieee", "acm", "association for computing machinery",
        "national academies press", "kluwer", "martinus nijhoff", "nomos", "mohr siebeck", "berghahn",
        "intellect", "zed books", "cnrs editions", "presses de sciences po", "manchester university",
        "edinburgh university", "oxford university", "cambridge university"
    ]

    /// ISBN publisher prefixes of large academic presses, for records without a publisher.
    nonisolated static func isAcademicISBN(_ isbn: String?) -> Bool {
        guard let isbn, let normalized = BookMetadataService.normalizedISBN(isbn) else { return false }
        let digits = normalized.count == 10 ? "978" + normalized.prefix(9) : normalized
        return academicISBNPrefixes.contains { digits.hasPrefix($0) }
    }

    private nonisolated static let academicISBNPrefixes = [
        "978019",                                           // Oxford University Press
        "9780521", "9781107", "9781108", "9781316", "9781009", // Cambridge University Press
        "9780415", "9781138", "9780367", "9781032",          // Routledge
        "9783319", "9783030", "9783031", "9783540", "9783642", // Springer
        "9781137", "9780230", "9781349", "97814039",         // Palgrave Macmillan
        "9780691", "9780300", "9780674", "9780226", "9780231", // Princeton, Yale, Harvard, Chicago, Columbia
        "9780262", "97808014", "97815017", "97808018", "97814214", // MIT, Cornell, Johns Hopkins
        "9780520", "97808047", "97815036", "97808203",       // California, Stanford, Georgia
        "9789004", "978311",                                 // Brill, De Gruyter
        "97807619", "97814129", "97814462", "97815264"       // SAGE
    ]

    /// Scholarly series such as "Studies in Security and International Affairs".
    private nonisolated static func isAcademicSeries(_ series: String?) -> Bool {
        guard let series, !series.isEmpty else { return false }
        return Normalized(series).containsAny(["studies", "studies in", "series in", "advances in", "lecture notes",
                                               "monographs", "research in", "contributions to", "perspectives on"])
    }

    // MARK: Genre

    nonisolated static func suggestGenre(
        subjects: [String] = [], title: String? = nil, summary: String? = nil
    ) -> FictionGenre? {
        let text = Normalized((subjects + [title, summary].compactMap { $0 }).joined(separator: " "))
        let matches: [(FictionGenre, [String])] = [
            (.scienceFiction, ["science fiction", "space opera", "cyberpunk", "dystopian", "dystopias"]),
            (.historical, ["historical fiction", "historical novel"]),
            (.graphicNovel, ["graphic novel", "graphic novels", "comic book", "comic books"]),
            (.shortStories, ["short stories", "short story"]),
            (.youngAdult, ["young adult", "juvenile fiction"]),
            (.children, ["children s fiction", "childrens fiction", "picture book", "picture books"]),
            (.fantasy, ["fantasy", "magic", "dragons"]),
            (.mystery, ["mystery", "detective fiction", "detective and mystery stories", "whodunit"]),
            (.thriller, ["thriller", "thrillers", "suspense fiction", "spy fiction", "spy stories"]),
            (.horror, ["horror", "ghost stories", "supernatural fiction"]),
            (.romance, ["romance", "love stories"]),
            (.crime, ["crime fiction", "noir", "organized crime"]),
            (.adventure, ["adventure fiction", "action and adventure", "adventure stories"]),
            (.literary, ["literary fiction", "domestic fiction"])
        ]
        return matches.first { text.containsAny($0.1) }?.0
    }
}

/// Lowercased, accent-free text with punctuation replaced by spaces, so terms match whole words:
/// " non fiction " matches "Non-fiction" and " novel " does not match "novelty".
nonisolated struct Normalized: Sendable {
    private(set) var padded: String

    init(_ text: String) {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let words = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        padded = " " + String(words).split(separator: " ").joined(separator: " ") + " "
    }

    func containsAny(_ terms: [String]) -> Bool {
        terms.contains { padded.contains(" \($0) ") }
    }

    mutating func remove(_ terms: [String]) {
        for term in terms { padded = padded.replacingOccurrences(of: " \(term) ", with: " ") }
    }
}
