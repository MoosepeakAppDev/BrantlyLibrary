import Foundation
import Observation

/// Groups of fields the cleanup tool can update, chosen together in its review table.
nonisolated enum CleanupField: String, CaseIterable, Identifiable, Sendable {
    case title = "Titles"
    case authors = "Authors"
    case publication = "Publication details"
    case category = "Categories"
    case extras = "Descriptions, subjects & covers"

    var id: Self { self }
}

/// How a record was matched to a catalog entry.
nonisolated enum CleanupMatch: Sendable, Equatable {
    case recordISBN
    case fileISBN
    case titleSearch(score: Double)
    case none

    var label: String {
        switch self {
        case .recordISBN: "ISBN on record"
        case .fileISBN: "ISBN in file"
        case .titleSearch(let score): "Title search (\(Int(score * 100))%)"
        case .none: "No catalog match"
        }
    }

    /// Matches accepted without review: an ISBN, or a title search that agrees closely.
    var isConfident: Bool {
        switch self {
        case .recordISBN, .fileISBN: true
        case .titleSearch(let score): score >= 0.85
        case .none: false
        }
    }
}

/// The proposed record for one book and why.
struct CleanupProposal {
    var proposed: Book
    var match: CleanupMatch
    var issues: [TitleIssue]
    var message: String
}

/// Finds an ISBN for a record, reads its catalog entry, and proposes corrected metadata.
enum BookMatcher {
    /// Minimum title-search score to use a candidate at all.
    static let searchThreshold = 0.6

    static func analyze(_ book: Book, file: URL?) async -> CleanupProposal {
        let fileStem = file?.deletingPathExtension().lastPathComponent
        var record = book
        var match = CleanupMatch.none
        var isbn = BookMetadataService.normalizedISBN(book.isbn ?? "")
        if isbn != nil { match = .recordISBN }

        // An ISBN printed in the file, and its embedded title, when the record has none.
        if isbn == nil, let file, [.pdf, .epub, .kepub].contains(book.format),
           let extracted = try? await BookMetadataService.extract(url: file, format: book.format) {
            if let found = extracted.isbn.flatMap(BookMetadataService.normalizedISBN) {
                isbn = found
                match = .fileISBN
            }
            if TitleAnalysis.issues(title: record.title, fileStem: fileStem).contains(.fileName), let title = extracted.title {
                record.title = title
            }
            if isUnknown(record.author), let author = extracted.author { record.author = author }
        }

        let parsed = TitleAnalysis.parse(record.title)
        if isbn == nil {
            let author = isUnknown(record.author) ? parsed.author : record.author
            if let candidate = await bestSearchMatch(title: parsed.title, author: author) {
                isbn = candidate.isbn
                match = .titleSearch(score: candidate.score)
            }
        }

        var proposed = book
        let message: String
        if let isbn, let metadata = try? await OpenLibraryService().fetchMetadata(isbn: isbn) {
            proposed = apply(metadata, isbn: isbn, to: book)
            message = "Matched \(isbn)"
        } else {
            // No catalog entry: offer the cleaned-up title and author, and categorize from what is known.
            if !parsed.title.isEmpty { proposed.title = parsed.title }
            if isUnknown(book.author), let author = isUnknown(record.author) ? parsed.author : record.author {
                proposed.author = author
            }
            proposed = BookCategorySuggester.applySuggestions(to: proposed)
            message = isbn.map { "No catalog record for \($0)" } ?? "No ISBN found"
        }
        let issues = TitleAnalysis.issues(
            title: book.title, fileStem: fileStem,
            catalogTitle: match == .none ? nil : proposed.title
        )
        return CleanupProposal(proposed: proposed, match: match, issues: issues, message: message)
    }

    /// Replaces bibliographic fields with the catalog's, which is the point of matching by ISBN.
    static func apply(_ metadata: ExtractedMetadata, isbn: String, to book: Book) -> Book {
        var result = book
        if let title = metadata.title { result.title = TitleAnalysis.headlineCased(title) }
        if let author = metadata.author { result.author = author }
        if let editors = metadata.editors { result.research.editors = editors }
        result.isbn = isbn
        if let publisher = metadata.publisher { result.publisher = publisher }
        if let date = metadata.publicationDate { result.publicationDateText = date }
        if let place = metadata.publicationPlace { result.publicationPlace = place }
        if let year = metadata.copyrightYear { result.copyrightYear = year }
        if let edition = metadata.edition { result.research.edition = edition }
        if let series = metadata.series { result.series = series }
        if result.description?.isEmpty ?? true, let summary = metadata.summary { result.description = summary }
        if let keywords = metadata.keywords {
            result.tags = Array(Set(result.tags + keywords.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })).sorted()
        }
        if !result.hasCover { result.coverData = metadata.coverData }
        result.research.metadataSource = "Library of Congress / Open Library"
        return BookCategorySuggester.applySuggestions(
            to: result, classifications: metadata.classifications ?? [], catalogHint: metadata.suggestedCategory
        )
    }

    /// The closest Open Library work for a title, when it is close enough to trust.
    static func bestSearchMatch(title: String, author: String?) async -> (isbn: String, author: String, score: Double)? {
        guard title.count >= 3, let candidates = try? await OpenLibraryService().search(title: title, author: author) else { return nil }
        let scored = candidates.map { candidate -> (String, String, Double) in
            let mainTitle = candidate.title.components(separatedBy: ":").first ?? candidate.title
            var score = max(TitleAnalysis.similarity(title, candidate.title), TitleAnalysis.similarity(title, mainTitle))
            if let author, !author.isEmpty {
                score += TitleAnalysis.authorsOverlap(author, candidate.author) ? 0.1 : -0.25
            }
            return (candidate.isbn, candidate.author, min(score, 1))
        }
        guard let best = scored.max(by: { $0.2 < $1.2 }), best.2 >= searchThreshold else { return nil }
        return best
    }

    private static func isUnknown(_ author: String) -> Bool {
        let trimmed = author.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || trimmed.localizedCaseInsensitiveCompare("Unknown author") == .orderedSame
    }

    /// The original record with only the chosen field groups taken from the proposal.
    static func merge(_ original: Book, _ proposed: Book, fields: Set<CleanupField>) -> Book {
        var result = original
        if fields.contains(.title) { result.title = proposed.title }
        if fields.contains(.authors) {
            result.author = proposed.author
            result.research.editors = proposed.research.editors
        }
        if fields.contains(.publication) {
            result.isbn = proposed.isbn
            result.publisher = proposed.publisher
            result.publicationDateText = proposed.publicationDateText
            result.publicationPlace = proposed.publicationPlace
            result.copyrightYear = proposed.copyrightYear
            result.research.edition = proposed.research.edition
            result.series = proposed.series
            result.research.metadataSource = proposed.research.metadataSource
        }
        if fields.contains(.extras) {
            result.description = proposed.description
            result.tags = proposed.tags
            result.coverData = proposed.coverData
        }
        if fields.contains(.category) {
            result.category = proposed.category
            result.genre = proposed.genre
        }
        return result
    }

    /// The field groups in which the proposal differs from the original.
    static func changes(_ original: Book, _ proposed: Book) -> Set<CleanupField> {
        var changed: Set<CleanupField> = []
        if original.title != proposed.title { changed.insert(.title) }
        if original.author != proposed.author || original.research.editors != proposed.research.editors { changed.insert(.authors) }
        if original.isbn != proposed.isbn || original.publisher != proposed.publisher
            || original.publicationDateText != proposed.publicationDateText || original.publicationPlace != proposed.publicationPlace
            || original.research.edition != proposed.research.edition || original.series != proposed.series {
            changed.insert(.publication)
        }
        if original.description != proposed.description || original.tags != proposed.tags
            || original.hasCover != proposed.hasCover { changed.insert(.extras) }
        if original.category != proposed.category || original.genre != proposed.genre { changed.insert(.category) }
        return changed
    }
}

/// Bulk ISBN lookup, title analysis, and categorization for library records or new files.
@MainActor @Observable
final class BookCleanup {
    enum Mode { case library, importing }

    enum Status: Equatable {
        case waiting, working, done, failed(String)
    }

    struct Item: Identifiable {
        let id: UUID
        var original: Book
        /// Files chosen for import; existing records use their managed copy.
        var sourceURL: URL?
        var proposal: CleanupProposal?
        var status = Status.waiting
        var include = false
        /// Whether the user changed `include`, so regrouping keeps their choice.
        var includeChosen = false
        /// Every edition's ISBN for the matched work, used to recognize other formats.
        var relatedISBNs: Set<String> = []
        /// How this import relates to other files and existing records.
        var grouping = BookGrouping.Decision.standalone

        var changes: Set<CleanupField> {
            proposal.map { BookMatcher.changes(original, $0.proposed) } ?? []
        }
    }

    let mode: Mode
    private(set) var items: [Item] = []
    var fields = Set(CleanupField.allCases)
    /// Imports other formats of a book as versions of one record.
    var combineFormats = true {
        didSet { regroup() }
    }
    /// Library records new files may belong to, captured when lookups start.
    @ObservationIgnored private var existingBooks: [Book] = []
    private(set) var isRunning = false
    private(set) var completed = 0
    private(set) var resultMessage: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var scopedURLs: [URL] = []
    @ObservationIgnored private var importedURLs: Set<URL> = []

    /// Files imported, or looked up and left out, so a watched folder need not offer them again.
    var handledURLs: [URL] {
        Array(importedURLs.union(items.filter { $0.status == .done }.compactMap(\.sourceURL)))
    }

    /// Concurrent lookups; catalog services throttle heavier use.
    private static let concurrentLookups = 3

    init(mode: Mode, books: [Book] = []) {
        self.mode = mode
        items = books.map { Item(id: $0.id, original: $0) }
    }

    var includedCount: Int { items.filter(\.include).count }

    /// The decision applied on import, honoring the Combine formats setting.
    func decision(for item: Item) -> BookGrouping.Decision {
        guard mode == .importing else { return .standalone }
        if !combineFormats, case .attach = item.grouping { return .standalone }
        return item.grouping
    }

    /// The record an item adds a format to, or duplicates, for display.
    func relatedTitle(for item: Item) -> String? {
        let target: UUID
        switch decision(for: item) {
        case .attach(let id), .duplicate(let id): target = id
        case .standalone, .primary: return nil
        }
        if let existing = existingBooks.first(where: { $0.id == target }) { return existing.title }
        return items.first { $0.id == target }.map { $0.proposal?.proposed.title ?? $0.original.title }
    }

    /// New records and added formats the import would create.
    var importCounts: (records: Int, formats: Int) {
        let plan = importPlan()
        return (plan.records.count, plan.formats.values.reduce(0) { $0 + $1.count })
    }

    func effectiveChanges(_ item: Item) -> Set<CleanupField> {
        item.changes.intersection(fields)
    }

    func setInclude(_ include: Bool, for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].include = include
        items[index].includeChosen = true
    }

    // MARK: Adding files

    /// Adds files, or every supported file inside chosen folders, as import candidates.
    func addFiles(_ urls: [URL]) {
        let extensions = Set(BookFormat.allCases.map { $0.rawValue.lowercased() })
        for url in urls {
            if url.startAccessingSecurityScopedResource() { scopedURLs.append(url) }
            var files: [URL] = []
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey],
                                                                options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let file = enumerator?.nextObject() as? URL {
                    if extensions.contains(file.pathExtension.lowercased()) { files.append(file) }
                }
            } else if extensions.contains(url.pathExtension.lowercased()) {
                files.append(url)
            }
            let known = Set(items.compactMap { $0.sourceURL?.standardizedFileURL })
            for file in files.sorted(by: { $0.path.localizedStandardCompare($1.path) == .orderedAscending })
            where !known.contains(file.standardizedFileURL) {
                guard let format = BookFormat(rawValue: file.pathExtension.uppercased()) else { continue }
                let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                let record = Book(title: file.deletingPathExtension().lastPathComponent, author: "Unknown author",
                                  format: format, filePath: file.path, fileSize: size, addedDate: Date())
                items.append(Item(id: record.id, original: record, sourceURL: file))
            }
        }
    }

    // MARK: Running

    func start(existing: [Book]) {
        guard !isRunning else { return }
        isRunning = true
        resultMessage = nil
        existingBooks = existing
        task = Task {
            // Repeats so files added during a run are also looked up.
            while !Task.isCancelled {
                let pending = items.filter { $0.status == .waiting }.map(\.id)
                if pending.isEmpty { break }
                var next = pending.makeIterator()
                await withTaskGroup(of: Void.self) { group in
                    func enqueue() {
                        guard !Task.isCancelled, let id = next.next() else { return }
                        group.addTask { await self.analyze(id) }
                    }
                    for _ in 0..<Self.concurrentLookups { enqueue() }
                    while await group.next() != nil { enqueue() }
                }
            }
            isRunning = false
        }
    }

    func stop() {
        task?.cancel()
    }

    private func analyze(_ id: UUID) async {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].status = .working
        let item = items[index]
        let file = item.sourceURL ?? (item.original.hasFile ? URL(fileURLWithPath: item.original.filePath) : nil)
        let proposal = await BookMatcher.analyze(item.original, file: file)
        // Other editions' ISBNs let a print PDF and an ebook EPUB of one work be recognized.
        var related: Set<String> = []
        if mode == .importing, let isbn = proposal.proposed.isbn, proposal.match != .none {
            related = await OpenLibraryService().relatedISBNs(isbn: isbn)
        }
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].proposal = proposal
        items[index].relatedISBNs = related
        items[index].status = .done
        if mode == .library {
            // Pre-select confident matches that change something.
            items[index].include = proposal.match.isConfident && !items[index].changes.isEmpty
        }
        completed += 1
        regroup()
    }

    /// Recomputes which import files are formats of the same book, and their default selection.
    private func regroup() {
        guard mode == .importing else { return }
        let candidates = items.filter { $0.status == .done }.map { item -> BookGrouping.Candidate in
            let record = item.proposal?.proposed ?? item.original
            let quality = (item.proposal?.match.isConfident == true ? 2 : 0) + (item.proposal?.match == CleanupMatch.none ? 0 : 1)
            return BookGrouping.Candidate(
                id: item.id, isExisting: false, formats: [item.original.format], isbn: record.isbn,
                relatedISBNs: item.relatedISBNs, title: record.title, author: record.author,
                fileStem: item.sourceURL?.deletingPathExtension().lastPathComponent, quality: quality
            )
        } + existingBooks.filter { $0.research.kind == .book }.map { book in
            BookGrouping.Candidate(
                id: book.id, isExisting: true,
                formats: Set((book.hasFile ? [book.format] : []) + book.alternateDocuments.map(\.format)),
                isbn: book.isbn, title: book.title, author: book.author
            )
        }
        let decisions = BookGrouping.decide(candidates)
        for index in items.indices where items[index].status == .done {
            items[index].grouping = decisions[items[index].id] ?? .standalone
            guard !items[index].includeChosen else { continue }
            // Duplicates start unchecked; new books and new formats are imported.
            if case .duplicate = decision(for: items[index]) {
                items[index].include = false
            } else {
                items[index].include = true
            }
        }
    }

    // MARK: Applying

    /// Saves the chosen changes, or imports the chosen files, in one catalog write.
    func apply(to library: LibraryManager) {
        let chosen = items.filter { $0.include }
        let records = chosen.map { item in
            item.proposal.map { BookMatcher.merge(item.original, $0.proposed, fields: fields) } ?? item.original
        }
        switch mode {
        case .library:
            let changed = zip(chosen, records).filter { $0.0.original != $0.1 }.map(\.1)
            library.updateBooks(changed)
            library.flushPendingSave()
            resultMessage = library.errorMessage ?? "Updated \(changed.count) record\(changed.count == 1 ? "" : "s")."
            if library.errorMessage == nil {
                for record in changed {
                    if let index = items.firstIndex(where: { $0.id == record.id }) {
                        items[index].original = record
                        items[index].include = false
                    }
                }
            }
        case .importing:
            let plan = importPlan()
            do {
                try library.addBooks(plan.records, attaching: plan.formats)
                importedURLs.formUnion(chosen.compactMap(\.sourceURL))
                let added = plan.formats.values.reduce(0) { $0 + $1.count }
                resultMessage = "Imported \(plan.records.count) book\(plan.records.count == 1 ? "" : "s")"
                    + (added > 0 ? " and \(added) additional format\(added == 1 ? "" : "s")." : ".")
                items.removeAll { item in chosen.contains { $0.id == item.id } }
                existingBooks = library.books
                regroup()
            } catch {
                resultMessage = "Could not import: \(error.localizedDescription)"
            }
        }
    }

    /// Checked files as new records, plus extra formats keyed by the record they join.
    /// A format whose intended record is not being imported becomes its own record.
    private func importPlan() -> (records: [Book], formats: [UUID: [URL]]) {
        let chosen = items.filter(\.include)
        let chosenIDs = Set(chosen.map(\.id))
        let existingIDs = Set(existingBooks.map(\.id))
        var records: [Book] = []
        var formats: [UUID: [URL]] = [:]
        for item in chosen {
            if case .attach(let target) = decision(for: item), let url = item.sourceURL,
               existingIDs.contains(target) || chosenIDs.contains(target) {
                formats[target, default: []].append(url)
            } else {
                records.append(item.proposal.map { BookMatcher.merge(item.original, $0.proposed, fields: fields) } ?? item.original)
            }
        }
        return (records, formats)
    }

    /// Ends access to chosen files and folders.
    func close() {
        task?.cancel()
        for url in scopedURLs { url.stopAccessingSecurityScopedResource() }
        scopedURLs = []
    }
}
