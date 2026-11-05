import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class LibraryBrowserState {
    var query = ""
    var category: BookCategory?
    var format: BookFormat?
    var tag = ""
    var sort = "Recently added"
    var grid = true
    var selectedID: UUID?
    var editing: Book?
    var removing: Book?
}

struct LibraryStorageView: View {
    @Environment(LibraryManager.self) private var library
    @Environment(FileImporter.self) private var importer
    @Environment(ReaderWorkspace.self) private var readers
    @Environment(\.dismiss) private var dismiss
    @State private var chooseFolder = false
    @State private var copying = false
    @State private var message: String?
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Library storage").font(.title2)
                Spacer()
                Button("Done") { dismiss() }.disabled(working)
            }
            Text(library.directory.path).font(.callout).textSelection(.enabled)
            Text("Choose a folder synced by the Nextcloud desktop client. Keep the entire library downloaded on each Mac.")
            Button("Open library folder…") {
                copying = false
                chooseFolder = true
            }
            Button("Copy current library to folder…") {
                copying = true
                chooseFolder = true
            }
            Text("Copy requires an empty folder and includes your books, covers, metadata, and saved PDF annotations. Your original library stays intact.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Button("Reload catalog from disk") {
                readers.closeAll()
                readers.browser.selectedID = nil
                library.reload()
                message = library.errorMessage ?? "Catalog reloaded."
            }
            Text("Use one computer at a time for changes and wait for Nextcloud to finish syncing before switching. File sync cannot lock edits across computers. Catalog snapshots are kept in History; conflicting copies require manual reconciliation.")
                .font(.callout).foregroundStyle(.secondary)
            if working { ProgressView("Copying library…") }
            if let message { Text(message).foregroundStyle(.secondary) }
        }
        .padding(24)
        .frame(width: 520)
        .disabled(importer.isImporting || working)
        .fileImporter(isPresented: $chooseFolder, allowedContentTypes: [.folder]) { result in
            do {
                let root = try result.get()
                working = true
                // Let the progress indicator render before file work starts.
                Task { @MainActor in
                    await Task.yield()
                    defer { working = false }
                    do {
                        if copying { try library.copyLibrary(to: root) }
                        else { try library.openLibrary(at: root) }
                        readers.closeAll()
                        readers.browser.selectedID = nil
                        message = "Library ready. Nextcloud manages upload and download status."
                    } catch { message = error.localizedDescription }
                }
            } catch { message = error.localizedDescription }
        }
    }
}
