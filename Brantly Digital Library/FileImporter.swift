import Foundation
import Observation
import PDFKit
import UniformTypeIdentifiers

@MainActor @Observable
final class FileImporter {
    var isPresented = false
    private(set) var isImporting = false
    private(set) var importProgress = 0.0

    static var contentTypes: [UTType] {
        BookFormat.allCases.compactMap { UTType(filenameExtension: $0.rawValue.lowercased()) }
    }

    func importBooks(from urls: [URL], into library: LibraryManager) async {
        guard !isImporting else { return }
        isImporting = true
        importProgress = 0
        defer { isImporting = false }
        var failures: [String] = []
        for (index, url) in urls.enumerated() {
            let accessed = url.startAccessingSecurityScopedResource()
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
                        book = metadata.applying(to: book)
                    } catch {
                        failures.append("\(url.lastPathComponent): Imported without extracted metadata. \(error.localizedDescription)")
                    }
                }
                // Keep access alive until the library has copied the original.
                try library.addBook(book)
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
            if accessed { url.stopAccessingSecurityScopedResource() }
            importProgress = Double(index + 1) / Double(urls.count)
            await Task.yield()
        }
        if !failures.isEmpty { library.errorMessage = failures.joined(separator: "\n") }
    }
}
