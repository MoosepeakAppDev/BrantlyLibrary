import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class LibraryBrowserState {
    var query = ""
    var category: BookCategory?
    var format: BookFormat?
    var tag = ""
    var referenceKind: ReferenceKind?
    var flag: BookFlag?
    // The shelf's sort is remembered between launches, like a Finder window's.
    var sort: BookSortKey = BookSortKey(rawValue: UserDefaults.standard.string(forKey: "bookshelfSort") ?? "") ?? .dateAdded {
        didSet { UserDefaults.standard.set(sort.rawValue, forKey: "bookshelfSort") }
    }
    var ascending: Bool = UserDefaults.standard.object(forKey: "bookshelfSortAscending") as? Bool ?? false {
        didSet { UserDefaults.standard.set(ascending, forKey: "bookshelfSortAscending") }
    }
    var grid = true
    /// Whether the selected book's file preview is shown beside its details.
    var showPreview = false
    /// Books selected on the shelf; ⌘-click and ⇧-click select several.
    var selectedIDs: Set<UUID> = []
    /// The single selected book, for views that show one book's details.
    var selectedID: UUID? {
        get { selectedIDs.count == 1 ? selectedIDs.first : nil }
        set { selectedIDs = newValue.map { [$0] } ?? [] }
    }
    var editing: Book?
    var removing: Book?
    /// Several books awaiting confirmation before removal.
    var removingIDs: Set<UUID>?
    var cleanupRequest: BookCleanupRequest?
    /// Books to look up a real title and author for.
    var findingDetailsIDs: Set<UUID>?

    /// Opens the cleanup tool for the books among `ids`; articles and other works use DOIs instead.
    func cleanUp(_ ids: Set<UUID>, in books: [Book]) {
        cleanupRequest = BookCleanupRequest(mode: .library, books: books.filter { ids.contains($0.id) && $0.research.kind == .book })
    }
}

/// What to do with the folder chosen in a library folder picker.
enum LibraryFolderAction {
    case open, copy, create

    var progressLabel: String {
        switch self {
        case .open: "Opening library…"
        case .copy: "Copying library…"
        case .create: "Creating library…"
        }
    }
}

/// Asks for a folder and opens, copies, or creates a library there.
/// Shared by Library storage and the recovery screen shown when a library cannot be loaded.
@MainActor
enum LibraryFolderPicker {
    /// A standard Open panel that can create folders, worded for the action.
    static func chooseFolder(for action: LibraryFolderAction) async -> URL? {
        switch action {
        case .open:
            await FolderPicker.chooseFolder(
                prompt: "Open Library",
                message: "Choose the folder that contains your library’s catalog.json.")
        case .create:
            await FolderPicker.chooseFolder(
                prompt: "Create Library",
                message: "Choose a folder for the new library, or click New Folder to make one. It must not already contain a library.")
        case .copy:
            await FolderPicker.chooseFolder(
                prompt: "Copy Library",
                message: "Choose an empty folder, or click New Folder to make one.")
        }
    }

    /// Downloads a cloud library's catalog off the main thread so the app stays responsive;
    /// opening the library then reads the local copy.
    static func fetchCatalog(in root: URL) async {
        let accessed = root.startAccessingSecurityScopedResource()
        defer { if accessed { root.stopAccessingSecurityScopedResource() } }
        try? await CloudFile.ensureLocal(root.appendingPathComponent("catalog.json"))
    }

    /// Runs the action on the chosen folder and returns a confirmation for the user.
    static func perform(_ action: LibraryFolderAction, at root: URL, library: LibraryManager, readers: ReaderWorkspace) throws -> String {
        switch action {
        case .open: try library.openLibrary(at: root)
        case .copy: try library.copyLibrary(to: root)
        case .create: try library.createLibrary(at: root)
        }
        readers.closeAll()
        readers.browser.selectedIDs = []
        return action == .create
            ? "New library ready in “\(root.lastPathComponent)”. Add books with the + button."
            : "Library ready. Your sync provider manages upload and download status."
    }
}

struct LibraryStorageView: View {
    @Environment(LibraryManager.self) private var library
    @Environment(FileImporter.self) private var importer
    @Environment(ReaderWorkspace.self) private var readers
    @Environment(LibrarySyncMonitor.self) private var syncMonitor
    @Environment(\.dismiss) private var dismiss
    @AppStorage("syncAutomatically") private var syncAutomatically = true
    @State private var working: LibraryFolderAction?
    @State private var message: String?

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Library storage").font(.title2)
                Spacer()
                Button("Done") { dismiss() }.disabled(working != nil)
            }
            storageOptions
        }
        .padding(24)
        .frame(width: 520)
        .disabled(importer.isImporting || working != nil)
        #else
        // A navigation bar keeps Done in reach; the options scroll, since they can be taller
        // than the sheet.
        NavigationStack {
            ScrollView {
                storageOptions
                    .padding(24)
                    .frame(maxWidth: 600, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .disabled(importer.isImporting || working != nil)
            }
            .navigationTitle("Library storage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(working != nil)
                }
            }
        }
        #endif
    }

    private var storageOptions: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 2) {
                Label(library.locationDescription.title, systemImage: library.locationDescription.symbol)
                    .font(.callout.weight(.semibold))
                Text(library.locationDescription.detail)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            syncSection
            Text("Choose a folder in iCloud Drive, Nextcloud, Dropbox, or another desktop-synced location. Keep the entire library downloaded on each Mac.")
            Button("Open library folder…") { choose(.open) }
            Button("New empty library…") { choose(.create) }
            Text("Creates a library in a folder that does not already contain one. Your current library stays intact.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Copy current library to folder…") { choose(.copy) }
                .disabled(!library.isAvailable)
            Text("Copy requires an empty folder and includes your books, covers, metadata, and saved PDF annotations. Your original library stays intact.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Use library stored on this Mac") { useLibraryOnThisMac() }
            Text("Opens the library kept in the app’s own storage, creating an empty one if there is none.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Button("Reload catalog from disk") {
                readers.closeAll()
                readers.browser.selectedID = nil
                Task {
                    await library.reloadInBackground()
                    message = library.errorMessage ?? "Catalog reloaded."
                }
            }
            .disabled(!library.isAvailable || library.isLoading)
            Text("Multiple Macs can contribute changes. The app coordinates writes and merges independent edits by record. If two Macs edit the same record before syncing, both versions are retained and the additional one is marked as a conflict. Catalog snapshots are kept in History.")
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            Button("Re-suggest automatic categories") {
                let changed = library.resuggestAutomaticCategories()
                message = library.errorMessage ?? (changed == 0
                    ? "Every automatic category is already up to date."
                    : "Updated the category of \(changed) item\(changed == 1 ? "" : "s").")
            }
            .disabled(!library.isAvailable)
            Text("Reassigns categories and genres from each record’s subjects, publisher, ISBN, and identifiers. Records with no supporting metadata become Uncategorized. Categories and genres you chose yourself are kept.")
                .font(.caption).foregroundStyle(.secondary)
            if let working { ProgressView(working.progressLabel) }
            if let message { Text(message).foregroundStyle(.secondary) }
        }
    }

    private var syncSection: some View {
        GroupBox("Sync") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    if syncMonitor.isSyncing { ProgressView().controlSize(.small) }
                    else { Image(systemName: syncMonitor.symbol).foregroundStyle(syncMonitor.state.isProblem ? .red : .secondary) }
                    Text(syncMonitor.summary).font(.callout)
                    Spacer(minLength: 0)
                    Button("Sync Now") {
                        Task { await syncMonitor.sync(library: library, canReload: !importer.isImporting) }
                    }
                    .disabled(syncMonitor.isSyncing || !library.isAvailable)
                }
                if let notice = syncMonitor.notice {
                    Text(notice).font(.caption).foregroundStyle(.teal)
                }
                if let lastSynced = syncMonitor.lastSynced {
                    Text("Last synced \(lastSynced.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Sync automatically when the app opens", isOn: $syncAutomatically)
                    .font(.callout)
                Text("Sync Now fetches the newest catalog from the cloud, loads changes made on another device, and shows what is still uploading or downloading.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func choose(_ action: LibraryFolderAction) {
        Task { @MainActor in
            guard let root = await LibraryFolderPicker.chooseFolder(for: action) else { return }
            working = action
            // Let the progress indicator render before file work starts.
            await Task.yield()
            if action == .open { await LibraryFolderPicker.fetchCatalog(in: root) }
            defer { working = nil }
            do { message = try LibraryFolderPicker.perform(action, at: root, library: library, readers: readers) }
            catch { message = error.localizedDescription }
        }
    }

    private func useLibraryOnThisMac() {
        do {
            try library.useLibraryOnThisMac()
            readers.closeAll()
            readers.browser.selectedIDs = []
            message = "Using the library stored on this Mac."
        } catch { message = error.localizedDescription }
    }
}

/// Shown in place of the library when it cannot be loaded, for example after its folder was
/// deleted or the app was reinstalled, so there is always a way to continue.
struct LibraryRecoveryView: View {
    @Environment(LibraryManager.self) private var library
    @Environment(ReaderWorkspace.self) private var readers
    @State private var working: LibraryFolderAction?
    @State private var message: String?

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "books.vertical.circle")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Your library could not be opened").font(.title2.bold())
            Text("The folder it was stored in may have been moved, deleted, or not yet downloaded. Open it again if it still exists, or start a new library.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 460)
            Text(library.locationDescription.title + " — " + library.locationDescription.detail)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            VStack(spacing: 10) {
                Button("Open Existing Library…") { choose(.open) }
                    .buttonStyle(.borderedProminent)
                Button("Create New Library in Folder…") { choose(.create) }
                Button("Start a Library on This Mac") {
                    do {
                        try library.useLibraryOnThisMac()
                        readers.closeAll()
                    } catch { message = error.localizedDescription }
                }
            }
            .controlSize(.large)
            .disabled(working != nil)
            if let working { ProgressView(working.progressLabel) }
            if let message { Text(message).foregroundStyle(.red).frame(maxWidth: 460) }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func choose(_ action: LibraryFolderAction) {
        Task { @MainActor in
            guard let root = await LibraryFolderPicker.chooseFolder(for: action) else { return }
            working = action
            await Task.yield()
            if action == .open { await LibraryFolderPicker.fetchCatalog(in: root) }
            defer { working = nil }
            // On success the library loads and this screen is replaced by it.
            do { _ = try LibraryFolderPicker.perform(action, at: root, library: library, readers: readers) }
            catch { message = error.localizedDescription }
        }
    }
}

extension LibraryManager {
    /// Where the library lives, in words, since the raw path alone does not say whether a
    /// folder is in iCloud Drive, another cloud provider, or only on this device.
    var locationDescription: (title: String, symbol: String, detail: String) {
        let path = directory.path
        if let range = path.range(of: "com~apple~CloudDocs") {
            let inside = String(path[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return ("iCloud Drive", "icloud", inside.isEmpty ? "iCloud Drive" : "iCloud Drive › " + inside.replacingOccurrences(of: "/", with: " › "))
        }
        if let range = path.range(of: "/Library/CloudStorage/") {
            let parts = path[range.upperBound...].split(separator: "/", maxSplits: 1).map(String.init)
            let provider = parts.first?.replacingOccurrences(of: "-", with: " ") ?? "Cloud storage"
            let inside = parts.count > 1 ? " › " + parts[1].replacingOccurrences(of: "/", with: " › ") : ""
            return (provider, "externaldrive.badge.icloud", provider + inside)
        }
        if path.hasPrefix(LibraryManager.defaultDirectory.path) {
            return ("This device only (app storage)", "internaldrive", path)
        }
        if path.contains("File Provider Storage") {
            return ("Cloud storage (Files app)", "externaldrive.badge.icloud", path)
        }
        return ("Folder on this device", "folder", path)
    }
}
