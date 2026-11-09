import Foundation
import Observation
import PDFKit
import UniformTypeIdentifiers

@MainActor @Observable
final class FileImporter {
    var isPresented = false
    private(set) var isImporting = false
    private(set) var importProgress = 0.0
    var isReviewPresented = false
    private(set) var reviewItems: [ImportReviewItem] = []

    static let lookUpKey = "lookUpMetadataOnImport"

    static var contentTypes: [UTType] {
        BookFormat.allCases.compactMap { UTType(filenameExtension: $0.rawValue.lowercased()) }
    }

    func importBooks(from urls: [URL], into library: LibraryManager) async {
        guard !isImporting else { return }
        isImporting = true
        importProgress = 0
        reviewItems = []
        isReviewPresented = false
        defer { isImporting = false }
        var failures: [String] = []
        for (index, url) in urls.enumerated() {
            let accessed = url.startAccessingSecurityScopedResource()
            var lookupSummary = "Local metadata extracted"
            do {
                guard let format = BookFormat(rawValue: url.pathExtension.uppercased()) else {
                    throw CocoaError(.fileReadUnsupportedScheme)
                }
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else {
                    throw CocoaError(.fileReadUnsupportedScheme)
                }
                var book = Book(
                    title: url.deletingPathExtension().lastPathComponent,
                    author: "Unknown author",
                    format: format, filePath: url.path,
                    fileSize: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                    addedDate: Date()
                )
                if [.pdf, .epub, .kepub].contains(format) {
                    do {
                        let metadata = try await BookMetadataService.extract(url: url, format: format)
                        book = metadata.applying(to: book, applyCategorySuggestion: true)
                    } catch {
                        failures.append("\(url.lastPathComponent): Imported without extracted metadata. \(error.localizedDescription)")
                    }
                }
                // Enrich every supported file in a multi-file import after local extraction.
                // PDFs can provide DOI/arXiv IDs and EPUBs commonly provide ISBNs. Lookup
                // failures are not import failures; the file is still added to the batch.
                if [.pdf, .epub, .kepub].contains(format),
                   UserDefaults.standard.object(forKey: Self.lookUpKey) as? Bool ?? true {
                    if let identifier = MetadataRetrieval.identifier(for: book) {
                        do {
                            book = try await MetadataRetrieval.retrieve(for: book)
                            lookupSummary = "Matched \(identifier.description) via \(book.research.metadataSource.isEmpty ? "online lookup" : book.research.metadataSource)"
                        } catch {
                            lookupSummary = "Imported; metadata lookup failed: \(error.localizedDescription)"
                        }
                    } else {
                        lookupSummary = "Imported; no DOI, ISBN, PMID, or arXiv ID found"
                    }
                }
                // Keep access alive until the library has copied the original.
                try library.addBook(book)
                reviewItems.append(ImportReviewItem(id: book.id, filename: url.lastPathComponent,
                                                    title: book.title, summary: lookupSummary, succeeded: true))
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                reviewItems.append(ImportReviewItem(id: UUID(), filename: url.lastPathComponent,
                                                    title: url.deletingPathExtension().lastPathComponent,
                                                    summary: error.localizedDescription, succeeded: false))
            }
            if accessed { url.stopAccessingSecurityScopedResource() }
            importProgress = Double(index + 1) / Double(urls.count)
            await Task.yield()
        }
        if !failures.isEmpty { library.errorMessage = failures.joined(separator: "\n") }
        isReviewPresented = urls.count > 1 && !reviewItems.isEmpty
    }
}

struct ImportReviewItem: Identifiable {
    let id: UUID
    let filename: String
    let title: String
    let summary: String
    let succeeded: Bool
}
