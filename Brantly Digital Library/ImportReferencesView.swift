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

enum ReferenceImportService {
    static let exportExtensions: Set<String> = ["ris", "bib", "bibtex"]

    /// Reads RIS/BibTeX files (or every such file in a chosen folder), resolves attachments
    /// relative to each export, skips records already in the library, and adds the rest in one save.
    @MainActor
    static func importReferences(from url: URL, into library: LibraryManager) throws -> ReferenceImportSummary {
        var summary = ReferenceImportSummary()
        let exports = exportFiles(at: url)
        summary.exportFiles = exports.count
        let root = ((try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false)
            ? url : url.deletingLastPathComponent()
        let documents = documentFiles(at: root)
        summary.discoveredFiles = documents.count
        var unusedDocuments = Set(documents.map { $0.standardizedFileURL })
        var accepted: [Book] = []
        // Keys of everything already present, so each check is a set lookup even for large imports.
        var known = Set(library.books.flatMap { ResearchUtilities.identityKeys($0) })
        for export in exports {
            let text = try String(contentsOf: export, encoding: .utf8)
            for reference in ReferenceImporter.parse(text, fileExtension: export.pathExtension) {
                var book = reference.book
                let linkedFile = resolveAttachment(reference.fileLinks, relativeTo: export.deletingLastPathComponent())
                if let linkedFile { unusedDocuments.remove(linkedFile.standardizedFileURL) }
                // Skip records already in the library or earlier in this import.
                let keys = ResearchUtilities.identityKeys(book)
                if keys.contains(where: known.contains) {
                    summary.duplicates.append(book.title)
                    continue
                }
                known.formUnion(keys)
                let discoveredFile = linkedFile == nil
                    ? bestMatch(for: book, among: Array(unusedDocuments)) : nil
                let attachment = linkedFile ?? discoveredFile
                if let file = attachment,
                   let format = BookFormat(rawValue: file.pathExtension.uppercased()) {
                        book.filePath = file.path
                        book.format = format
                        book.fileSize = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                        summary.withFiles += 1
                        unusedDocuments.remove(file.standardizedFileURL)
                        if linkedFile == nil { summary.matchedByDiscovery += 1 }
                } else if !reference.fileLinks.isEmpty {
                    summary.missingFiles += 1
                }
                book.addedDate = Date()
                accepted.append(book)
            }
        }
        // Keep every file from a migration. Files that cannot be matched safely become standalone
        // records so the user can attach or merge them later instead of silently losing them.
        for file in unusedDocuments.sorted(by: { $0.path < $1.path }) {
            guard let format = BookFormat(rawValue: file.pathExtension.uppercased()) else { continue }
            let title = file.deletingPathExtension().lastPathComponent
            var book = Book(title: title, author: "Unknown Author", format: format,
                            filePath: file.path,
                            fileSize: (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0,
                            addedDate: Date(), category: .academic)
            if format == .pdf, let doi = CrossrefService.detectDOI(in: book) { book.research.doi = doi }
            let keys = ResearchUtilities.identityKeys(book)
            guard !keys.contains(where: known.contains) else { continue }
            known.formUnion(keys)
            accepted.append(book)
            summary.standaloneFiles += 1
        }
        try library.addBooks(accepted)
        summary.imported = accepted.count
        return summary
    }

    /// The export itself, or every RIS/BibTeX file recursively inside a chosen folder.
    static func exportFiles(at url: URL) -> [URL] {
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
    static func documentFiles(at root: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        return enumerator.compactMap { item in
            guard let file = item as? URL,
                  BookFormat(rawValue: file.pathExtension.uppercased()) != nil else { return nil }
            return file
        }.sorted { $0.path < $1.path }
    }

    /// Conservatively matches an unlinked export record to a file. DOI is authoritative; a
    /// filename match requires substantial title overlap so unrelated PDFs are not attached.
    static func bestMatch(for book: Book, among files: [URL]) -> URL? {
        if let doi = CrossrefService.normalizedDOI(book.research.doi) {
            let doiMatches = files.filter { file in
                guard file.pathExtension.lowercased() == "pdf" else { return false }
                var probe = book
                probe.filePath = file.path
                return CrossrefService.detectDOI(in: probe)?.localizedCaseInsensitiveCompare(doi) == .orderedSame
            }
            if doiMatches.count == 1 { return doiMatches[0] }
        }

        let titleTokens = matchTokens(book.title)
        guard titleTokens.count >= 2 else { return nil }
        let scored = files.map { file -> (URL, Double) in
            let fileTokens = matchTokens(file.deletingPathExtension().lastPathComponent)
            guard !fileTokens.isEmpty else { return (file, 0) }
            let overlap = titleTokens.intersection(fileTokens).count
            let coverage = Double(overlap) / Double(titleTokens.count)
            let precision = Double(overlap) / Double(fileTokens.count)
            return (file, coverage * 0.7 + precision * 0.3)
        }.sorted { $0.1 > $1.1 }
        guard let best = scored.first, best.1 >= 0.72,
              scored.count == 1 || best.1 - scored[1].1 >= 0.12 else { return nil }
        return best.0
    }

    static func matchTokens(_ value: String) -> Set<String> {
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
            library.errorMessage = nil
            // Keep folder access open while attachments are copied into the library.
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() }; working = false }
            do { result = try ReferenceImportService.importReferences(from: url, into: library).message }
            catch { library.errorMessage = "Import failed: \(error.localizedDescription)" }
        }
    }
}
