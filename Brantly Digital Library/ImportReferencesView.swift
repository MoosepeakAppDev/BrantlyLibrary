import SwiftUI
import UniformTypeIdentifiers

/// The outcome of importing one or more reference files.
struct ReferenceImportSummary {
    var imported = 0
    var withFiles = 0
    var duplicates: [String] = []
    var missingFiles = 0
    var exportFiles = 0
    var discoveredFiles = 0
    var matchedByDiscovery = 0
    var standaloneFiles = 0

    var message: String {
        guard exportFiles > 0 else { return "No RIS or BibTeX files were found." }
        var parts = ["Imported \(imported) reference\(imported == 1 ? "" : "s")"]
        if withFiles > 0 { parts.append("\(withFiles) with attached files") }
        if matchedByDiscovery > 0 { parts.append("\(matchedByDiscovery) matched by metadata or filename") }
        if standaloneFiles > 0 { parts.append("\(standaloneFiles) unmatched file\(standaloneFiles == 1 ? "" : "s") imported separately") }
        if !duplicates.isEmpty { parts.append("skipped \(duplicates.count) already in your library") }
        if missingFiles > 0 { parts.append("\(missingFiles) linked file\(missingFiles == 1 ? " was" : "s were") not found") }
        return parts.joined(separator: "; ") + "."
    }
}

/// Matches export records to document files. Each file's words are indexed once, so matching
/// thousands of records against thousands of files costs a few lookups per record instead of
/// comparing every pair, which would take hours for a large library.
struct DocumentMatcher {
    private let files: [URL]
    private let tokens: [Set<String>]
    private var postings: [String: [Int]] = [:]
    private let indexByURL: [URL: Int]
    private var used: Set<Int> = []

    init(files: [URL]) {
        self.files = files
        var tokens: [Set<String>] = []
        var indexByURL: [URL: Int] = [:]
        var postings: [String: [Int]] = [:]
        tokens.reserveCapacity(files.count)
        for (index, file) in files.enumerated() {
            let words = ReferenceImportService.matchTokens(file.deletingPathExtension().lastPathComponent)
            tokens.append(words)
            indexByURL[file.standardizedFileURL] = index
            for word in words { postings[word, default: []].append(index) }
        }
        self.tokens = tokens
        self.indexByURL = indexByURL
        self.postings = postings
    }

    var unusedFiles: [URL] { files.indices.filter { !used.contains($0) }.map { files[$0] } }

    func isUnused(_ url: URL) -> Bool {
        indexByURL[url.standardizedFileURL].map { !used.contains($0) } ?? false
    }

    mutating func claim(_ url: URL) {
        if let index = indexByURL[url.standardizedFileURL] { used.insert(index) }
    }

    /// A filename match requires substantial title overlap so unrelated files are not attached,
    /// and a clear lead over the runner-up.
    func titleMatch(for book: Book) -> URL? {
        let titleTokens = ReferenceImportService.matchTokens(book.title)
        guard titleTokens.count >= 2 else { return nil }
        // A score of 0.72 needs at least 60% of the title's words in the filename, so a match
        // must contain one of the title's rarest words; the others are never worth searching.
        let allowedMissing = Int(0.4 * Double(titleTokens.count) + 1e-9)
        let rarest = titleTokens.sorted { (postings[$0]?.count ?? 0) < (postings[$1]?.count ?? 0) }.prefix(allowedMissing + 1)
        var candidates = Set<Int>()
        for word in rarest { candidates.formUnion(postings[word] ?? []) }
        candidates.subtract(used)

        var best: (index: Int, score: Double)?
        var runnerUp = 0.0
        for index in candidates {
            let fileTokens = tokens[index]
            guard !fileTokens.isEmpty else { continue }
            let overlap = Double(titleTokens.intersection(fileTokens).count)
            let score = overlap / Double(titleTokens.count) * 0.7 + overlap / Double(fileTokens.count) * 0.3
            if let current = best, score <= current.score {
                runnerUp = max(runnerUp, score)
            } else {
                if let current = best { runnerUp = max(runnerUp, current.score) }
                best = (index, score)
            }
        }
        guard let best, best.score >= 0.72,
              files.count - used.count == 1 || best.score - runnerUp >= 0.12 else { return nil }
        return files[best.index]
    }
}

enum ReferenceImportService {
    static let exportExtensions: Set<String> = ["ris", "bib", "bibtex"]
    /// Reports what the import is doing and, when known, how far along it is (0...1).
    typealias Progress = @MainActor (String, Double?) -> Void
    private static let batchSize = 250

    /// Reads RIS/BibTeX files (or every such file in a chosen folder), resolves attachments
    /// relative to each export, skips records already in the library, and adds the rest in
    /// batches so a large import keeps the app responsive.
    @MainActor
    static func importReferences(from url: URL, into library: LibraryManager,
                                 progress: @escaping Progress = { _, _ in }) async throws -> ReferenceImportSummary {
        var summary = ReferenceImportSummary()
        progress("Looking for references and files…", nil)
        let (exports, documents, root): ([URL], [URL], URL) = await Task.detached {
            let exports = exportFiles(at: url)
            let root = ((try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false)
                ? url : url.deletingLastPathComponent()
            return (exports, documentFiles(at: root), root)
        }.value
        _ = root
        summary.exportFiles = exports.count
        summary.discoveredFiles = documents.count
        var matcher = DocumentMatcher(files: documents)
        var accepted: [Book] = []
        // Keys of everything already present, so each check is a set lookup even for large imports.
        var known = Set(library.books.flatMap { ResearchUtilities.identityKeys($0) })
        // DOIs printed in the PDFs, read once and only if some record needs them.
        var doiIndex: [String: [URL]]?
        var doiByFile: [URL: String] = [:]
        func ensureDOIIndex() async {
            guard doiIndex == nil else { return }
            let pdfs = matcher.unusedFiles.filter { $0.pathExtension.lowercased() == "pdf" }
            progress("Reading DOIs from \(pdfs.count) PDFs…", nil)
            doiByFile = await scanDOIs(in: pdfs) { done in progress("Reading DOIs from \(pdfs.count) PDFs…", Double(done) / Double(max(pdfs.count, 1))) }
            var index: [String: [URL]] = [:]
            for (file, doi) in doiByFile { index[doi.lowercased(), default: []].append(file) }
            doiIndex = index
        }

        for export in exports {
            let text = try String(contentsOf: export, encoding: .utf8)
            let references = ReferenceImporter.parse(text, fileExtension: export.pathExtension)
            for (position, reference) in references.enumerated() {
                var book = reference.book
                let linkedFile = resolveAttachment(reference.fileLinks, relativeTo: export.deletingLastPathComponent())
                if let linkedFile { matcher.claim(linkedFile) }
                // Skip records already in the library or earlier in this import.
                let keys = ResearchUtilities.identityKeys(book)
                if keys.contains(where: known.contains) {
                    summary.duplicates.append(book.title)
                    continue
                }
                known.formUnion(keys)
                var discoveredFile: URL?
                if linkedFile == nil {
                    // DOI is authoritative; otherwise fall back to the filename.
                    if let doi = CrossrefService.normalizedDOI(book.research.doi) {
                        await ensureDOIIndex()
                        let hits = (doiIndex?[doi.lowercased()] ?? []).filter { matcher.isUnused($0) }
                        if hits.count == 1 { discoveredFile = hits[0] }
                    }
                    discoveredFile = discoveredFile ?? matcher.titleMatch(for: book)
                }
                if let file = linkedFile ?? discoveredFile,
                   let format = BookFormat(rawValue: file.pathExtension.uppercased()) {
                    book.filePath = file.path
                    book.format = format
                    book.fileSize = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                    summary.withFiles += 1
                    matcher.claim(file)
                    if linkedFile == nil { summary.matchedByDiscovery += 1 }
                } else if !reference.fileLinks.isEmpty {
                    summary.missingFiles += 1
                }
                book.addedDate = Date()
                accepted.append(book)
                if position % 200 == 0 {
                    progress("Matching references to files… \(position) of \(references.count)", Double(position) / Double(max(references.count, 1)))
                    await Task.yield()
                }
            }
        }
        // Keep every file from a migration. Files that cannot be matched safely become standalone
        // records so the user can attach or merge them later instead of silently losing them.
        let leftovers = matcher.unusedFiles.sorted { $0.path < $1.path }
        if leftovers.contains(where: { $0.pathExtension.lowercased() == "pdf" }) { await ensureDOIIndex() }
        for file in leftovers {
            guard let format = BookFormat(rawValue: file.pathExtension.uppercased()) else { continue }
            let title = file.deletingPathExtension().lastPathComponent
            var book = Book(title: title, author: "Unknown Author", format: format,
                            filePath: file.path,
                            fileSize: (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0,
                            addedDate: Date(), category: .academic)
            if format == .pdf, let doi = doiByFile[file] { book.research.doi = doi }
            let keys = ResearchUtilities.identityKeys(book)
            guard !keys.contains(where: known.contains) else { continue }
            known.formUnion(keys)
            accepted.append(book)
            summary.standaloneFiles += 1
        }

        // Adding copies each file into the library, so do it in batches that report progress.
        var added = 0
        while added < accepted.count {
            let batch = Array(accepted[added..<min(added + batchSize, accepted.count)])
            progress("Adding to your library… \(added) of \(accepted.count)", Double(added) / Double(max(accepted.count, 1)))
            await Task.yield()
            try library.addBooks(batch)
            added += batch.count
        }
        summary.imported = accepted.count
        progress("Done", 1)
        return summary
    }

    /// Reads the DOI printed on the first pages of each PDF, a few files at a time in parallel.
    private static func scanDOIs(in files: [URL], progress: @escaping @MainActor (Int) -> Void) async -> [URL: String] {
        var results: [URL: String] = [:]
        var done = 0
        await withTaskGroup(of: (URL, String?).self) { group in
            var iterator = files.makeIterator()
            let width = max(2, ProcessInfo.processInfo.activeProcessorCount)
            func addNext() -> Bool {
                guard let file = iterator.next() else { return false }
                group.addTask { (file, CrossrefService.detectDOI(at: file)) }
                return true
            }
            for _ in 0..<width where addNext() {}
            for await (file, doi) in group {
                done += 1
                if let doi { results[file] = doi }
                if done % 100 == 0 { await progress(done) }
                _ = addNext()
            }
        }
        return results
    }

    /// The export itself, or every RIS/BibTeX file recursively inside a chosen folder.
    nonisolated static func exportFiles(at url: URL) -> [URL] {
        let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        guard isDirectory else { return exportExtensions.contains(url.pathExtension.lowercased()) ? [url] : [] }
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil,
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [URL] = []
        for case let file as URL in enumerator {
            if exportExtensions.contains(file.pathExtension.lowercased()) { found.append(file) }
        }
        return found.sorted { $0.path < $1.path }
    }

    /// Every supported book or PDF recursively inside the selected migration folder.
    nonisolated static func documentFiles(at root: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        return enumerator.compactMap { item in
            guard let file = item as? URL,
                  BookFormat(rawValue: file.pathExtension.uppercased()) != nil else { return nil }
            return file
        }.sorted { $0.path < $1.path }
    }

    nonisolated static func matchTokens(_ value: String) -> Set<String> {
        let ignored: Set<String> = ["a", "an", "and", "of", "the", "in", "on", "for", "to", "with", "pdf", "full", "text"]
        let folded = value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        return Set(folded.components(separatedBy: .alphanumerics.inverted)
            .filter { $0.count > 1 && !ignored.contains($0) })
    }

    /// Finds the first linked file that exists and is a supported format. Links may be relative
    /// to the export (Zotero's "files/12/x.pdf"), absolute paths, or file:// URLs. Absolute paths
    /// outside the chosen folder are usually not readable from the sandbox.
    static func resolveAttachment(_ links: [String], relativeTo base: URL) -> URL? {
        for link in links {
            let decoded = link.removingPercentEncoding ?? link
            let candidates: [URL]
            if decoded.hasPrefix("file://"), let url = URL(string: link) {
                candidates = [url]
            } else if decoded.hasPrefix("/") {
                candidates = [URL(fileURLWithPath: decoded)]
            } else {
                // Mendeley omits the leading slash from absolute paths; try both readings.
                candidates = [base.appendingPathComponent(decoded), URL(fileURLWithPath: "/" + decoded)]
            }
            for candidate in candidates where BookFormat(rawValue: candidate.pathExtension.uppercased()) != nil {
                if FileManager.default.isReadableFile(atPath: candidate.path) { return candidate }
            }
        }
        return nil
    }
}

/// Imports references exported from Zotero, Mendeley, ReadCube, EndNote and similar tools.
struct ImportReferencesView: View {
    @Environment(LibraryManager.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false
    @State private var working = false
    @State private var result: String?
    @State private var progressMessage: String?
    @State private var progressFraction: Double?

    private static var allowedTypes: [UTType] {
        [.folder] + ["ris", "bib", "bibtex"].compactMap { UTType(filenameExtension: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import references").font(.title2.bold())
            Text("Choose a ReadCube export folder containing an RIS or BibTeX file and its PDFs. The entire folder is scanned; unlinked PDFs are matched by DOI or title and unmatched files are still imported.")
            VStack(alignment: .leading, spacing: 6) {
                Label("Zotero: File ▸ Export Library… ▸ RIS or BibTeX, with Export Files checked. Choose the exported folder to bring PDFs along.", systemImage: "1.circle")
                Label("ReadCube Papers: export as RIS or BibTeX, place the export with your PDF folder, then choose their common folder here.", systemImage: "2.circle")
                Label("References without a PDF are added as reference-only records. Attach files later from the book details.", systemImage: "3.circle")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            if working {
                VStack(alignment: .leading, spacing: 6) {
                    if let progressFraction { ProgressView(value: progressFraction) } else { ProgressView().progressViewStyle(.linear) }
                    Text(progressMessage ?? "Working…").font(.callout).foregroundStyle(.secondary)
                    Text("Large libraries take a while. You can keep using the app; leave this window open until it finishes.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let result { Text(result).font(.callout).textSelection(.enabled) }
            if let error = library.errorMessage { Text(error).foregroundStyle(.red) }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button(result == nil ? "Cancel" : "Done") { dismiss() }
                Button("Choose File or Folder…") { choosing = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(working)
            }
        }
        .padding(24)
        .frame(width: 560)
        .fileImporter(isPresented: $choosing, allowedContentTypes: Self.allowedTypes) { outcome in
            guard case .success(let url) = outcome else { return }
            working = true
            result = nil
            progressMessage = nil
            progressFraction = nil
            library.errorMessage = nil
            // Keep folder access open while attachments are copied into the library.
            let accessed = url.startAccessingSecurityScopedResource()
            Task {
                defer {
                    if accessed { url.stopAccessingSecurityScopedResource() }
                    working = false
                    progressMessage = nil
                }
                do {
                    result = try await ReferenceImportService.importReferences(from: url, into: library) { message, fraction in
                        progressMessage = message
                        progressFraction = fraction
                    }.message
                } catch { library.errorMessage = "Import failed: \(error.localizedDescription)" }
            }
        }
    }
}
