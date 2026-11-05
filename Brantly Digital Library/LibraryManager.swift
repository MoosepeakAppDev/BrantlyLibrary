import Foundation
import Observation

enum LibraryStorageError: LocalizedError {
    case changed, invalidPath, destinationNotEmpty, unavailable
    var errorDescription: String? {
        switch self {
        case .changed: "The catalog changed on disk. Wait for Nextcloud to finish syncing, then reload the library before editing again."
        case .invalidPath: "The catalog contains a file path outside its library folder."
        case .destinationNotEmpty: "Choose an empty folder for a library copy. To use an existing library, choose Open library folder."
        case .unavailable: "The library is unavailable. Reconnect its folder before making changes."
        }
    }
}

@MainActor @Observable
final class LibraryManager {
    private(set) var books: [Book] = []
    private(set) var directory: URL
    private(set) var libraryID: UUID?
    var errorMessage: String?
    private var library: Library?
    private var loadedCatalog: Data?
    private var scopedURLs: [URL] = []
    /// Hashes of covers known to match disk, so unchanged covers are not reread on every save.
    private var savedCovers: [String: Int] = [:]
    /// Whether the catalog as loaded has already been copied to History in this session.
    private var loadedSnapshotArchived = false
    private let remembersLocation: Bool
    private static let bookmarkKey = "libraryFolderBookmark"

    init(directory: URL? = nil) {
        remembersLocation = directory == nil
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BrantlyLibrary/Default Library", isDirectory: true)
        do {
            if directory == nil, let bookmark = UserDefaults.standard.data(forKey: Self.bookmarkKey) {
                var stale = false
                let saved = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope], bookmarkDataIsStale: &stale)
                if saved.startAccessingSecurityScopedResource() { scopedURLs.append(saved) }
                self.directory = saved
                // Never recreate a shared catalog when its folder is offline or not downloaded.
                try load(from: saved, createIfMissing: false)
                if stale { try remember(saved) }
            } else {
                try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
                try load(from: self.directory, createIfMissing: true)
            }
        } catch {
            errorMessage = "Could not load your library: \(error.localizedDescription)"
        }
    }

    isolated deinit {
        for url in scopedURLs { url.stopAccessingSecurityScopedResource() }
    }

    private func decode(_ data: Data, at root: URL) throws -> Library {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var snapshot = try decoder.decode(Library.self, from: data)
        snapshot.books = try snapshot.books.map { book in
            var resolved = book
            // Legacy catalogs used absolute paths. Managed files already have UUID names.
            let relative = book.filePath.hasPrefix("/") ? URL(fileURLWithPath: book.filePath).lastPathComponent : book.filePath
            let file = root.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
            let base = root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
            guard file.path.hasPrefix(base) else { throw LibraryStorageError.invalidPath }
            for attachment in book.alternateDocuments {
                guard attachment.filename == URL(fileURLWithPath: attachment.filename).lastPathComponent,
                      !attachment.filename.hasPrefix("."),
                      root.appendingPathComponent(attachment.filename).resolvingSymlinksInPath().path.hasPrefix(base)
                else { throw LibraryStorageError.invalidPath }
            }
            resolved.filePath = file.path
            // Covers live beside the catalog; older catalogs still carry them inline.
            if resolved.coverData == nil {
                resolved.coverData = try? Data(contentsOf: Self.coverURL(for: book.id, in: root))
            }
            return resolved
        }
        snapshot.pathString = root.path
        return snapshot
    }

    /// A catalog ready to write, plus cover images that must be written alongside it.
    private struct EncodedCatalog {
        var data: Data
        var covers: [(url: URL, data: Data)]
    }

    private func encode(_ snapshot: Library, at root: URL) throws -> EncodedCatalog {
        var portable = snapshot
        portable.pathString = "."
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        var covers: [(url: URL, data: Data)] = []
        portable.books = try snapshot.books.map { book in
            var stored = book
            let path = URL(fileURLWithPath: book.filePath).standardizedFileURL.resolvingSymlinksInPath().path
            guard path.hasPrefix(base) else { throw LibraryStorageError.invalidPath }
            stored.filePath = String(path.dropFirst(base.count))
            // Keep image bytes out of catalog.json so each save and History snapshot stays small.
            if let cover = book.coverData {
                let url = Self.coverURL(for: book.id, in: root)
                if savedCovers[url.path] != cover.hashValue { covers.append((url, cover)) }
                stored.coverData = nil
            }
            return stored
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return EncodedCatalog(data: try encoder.encode(portable), covers: covers)
    }

    private static func coverURL(for id: UUID, in root: URL) -> URL {
        root.appendingPathComponent("Covers", isDirectory: true).appendingPathComponent(id.uuidString + ".cover")
    }

    /// Writes only covers that differ from what is already on disk.
    @discardableResult
    private func writeCovers(_ covers: [(url: URL, data: Data)]) throws -> [URL] {
        var written: [URL] = []
        for cover in covers {
            if (try? Data(contentsOf: cover.url)) != cover.data {
                try FileManager.default.createDirectory(at: cover.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try cover.data.write(to: cover.url, options: .atomic)
                written.append(cover.url)
            }
            savedCovers[cover.url.path] = cover.data.hashValue
        }
        return written
    }

    private func load(from root: URL, createIfMissing: Bool) throws {
        let catalog = root.appendingPathComponent("catalog.json")
        let snapshot: Library
        let data: Data?
        if FileManager.default.fileExists(atPath: catalog.path) {
            data = try Data(contentsOf: catalog)
            snapshot = try decode(data ?? Data(), at: root)
        } else if createIfMissing {
            if remembersLocation, let legacy = UserDefaults.standard.data(forKey: "libraries") {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                snapshot = try decoder.decode([Library].self, from: legacy).first ??
                    Library(name: "My Library", pathString: root.path, books: [])
            } else {
                snapshot = Library(name: "My Library", pathString: root.path, books: [])
            }
            let encoded = try encode(snapshot, at: root)
            try writeCovers(encoded.covers)
            data = encoded.data
            try writeNewCatalog(encoded.data, to: catalog)
        } else { throw LibraryStorageError.unavailable }
        directory = root
        library = snapshot
        libraryID = snapshot.id
        loadedCatalog = data
        loadedSnapshotArchived = false
        books = snapshot.books
        errorMessage = nil
    }

    func reload() {
        do { try load(from: directory, createIfMissing: false) }
        catch { errorMessage = error.localizedDescription }
    }

    private func writeNewCatalog(_ data: Data, to catalog: URL) throws {
        let temporary = catalog.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString + ".tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try data.write(to: temporary, options: .atomic)
        // Moving into place refuses an existing destination without exposing a partial catalog.
        try FileManager.default.moveItem(at: temporary, to: catalog)
    }

    private func remember(_ root: URL) throws {
        guard remembersLocation else { return }
        let data = try root.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
    }

    func openLibrary(at root: URL) throws {
        let accessed = root.startAccessingSecurityScopedResource()
        do {
            // Validate before changing either the current library or its saved bookmark.
            _ = try decode(Data(contentsOf: root.appendingPathComponent("catalog.json")), at: root)
            try remember(root)
            try load(from: root, createIfMissing: false)
            if accessed { scopedURLs.append(root) }
        } catch {
            if accessed { root.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    func copyLibrary(to root: URL) throws {
        guard var snapshot = library else { throw LibraryStorageError.unavailable }
        let accessed = root.startAccessingSecurityScopedResource()
        defer { if accessed { root.stopAccessingSecurityScopedResource() } }
        guard try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]).isEmpty else {
            throw LibraryStorageError.destinationNotEmpty
        }
        guard try Data(contentsOf: directory.appendingPathComponent("catalog.json")) == loadedCatalog else { throw LibraryStorageError.changed }
        var created: [URL] = []
        do {
            snapshot.books = try books.map { book in
                let source = URL(fileURLWithPath: book.filePath)
                let destination = root.appendingPathComponent(book.id.uuidString).appendingPathExtension(source.pathExtension)
                try FileManager.default.copyItem(at: source, to: destination)
                created.append(destination)
                for attachment in book.alternateDocuments {
                    let attachmentSource = directory.appendingPathComponent(attachment.filename)
                    let attachmentDestination = root.appendingPathComponent(attachment.filename)
                    if !FileManager.default.fileExists(atPath: attachmentDestination.path) {
                        try FileManager.default.copyItem(at: attachmentSource, to: attachmentDestination)
                        created.append(attachmentDestination)
                    }
                }
                var copy = book
                copy.filePath = destination.path
                return copy
            }
            let catalog = root.appendingPathComponent("catalog.json")
            let encoded = try encode(snapshot, at: root)
            created += try writeCovers(encoded.covers)
            try writeNewCatalog(encoded.data, to: catalog)
            created.append(catalog)
        } catch {
            for file in created { try? FileManager.default.removeItem(at: file) }
            throw error
        }
        // Originals remain untouched; only switch once a complete, portable copy exists.
        try openLibrary(at: root)
    }

    private func persist(_ updated: [Book], configure: ((inout Library) -> Void)? = nil) throws {
        guard var snapshot = library else { throw LibraryStorageError.unavailable }
        snapshot.books = updated
        configure?(&snapshot)
        let encoded = try encode(snapshot, at: directory)
        let data = encoded.data
        let catalog = directory.appendingPathComponent("catalog.json")
        let history = directory.appendingPathComponent("History", isDirectory: true)
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: catalog, options: .forReplacing, error: &coordinationError) { url in
            do {
                guard try Data(contentsOf: url) == loadedCatalog else { throw LibraryStorageError.changed }
                // Covers are written only once the catalog is known to be current, so a stale
                // copy can never overwrite a cover changed on another Mac.
                try writeCovers(encoded.covers)
                try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
                // Unique snapshots survive sync collisions on catalog.json. The catalog as loaded
                // is archived once per session; after that, each save's result is the prior state.
                if let loadedCatalog, !loadedSnapshotArchived {
                    try loadedCatalog.write(to: history.appendingPathComponent(UUID().uuidString + ".json"), options: .atomic)
                }
                try data.write(to: history.appendingPathComponent(UUID().uuidString + ".json"), options: .atomic)
                try data.write(to: url, options: .atomic)
            } catch { writeError = error }
        }
        if let coordinationError { throw coordinationError }
        if let writeError { throw writeError }
        loadedSnapshotArchived = true
        Self.pruneHistory(in: history)
        loadedCatalog = data
        library = snapshot
        books = updated
    }

    static let historyRecentCount = 50
    static let historyDailyDays = 60

    /// Keeps the most recent snapshots, then the newest snapshot of each day for two months.
    /// Older snapshots are deleted. Failures are ignored; pruning never blocks a save.
    static func pruneHistory(in history: URL, now: Date = Date()) {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: history, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return }
        let dated = files.filter { $0.pathExtension == "json" }.map { url in
            (url: url, date: (try? url.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast)
        }.sorted { $0.date > $1.date }
        let calendar = Calendar.current
        let cutoff = calendar.date(byAdding: .day, value: -historyDailyDays, to: now) ?? now
        var keptDays: Set<DateComponents> = []
        for (index, snapshot) in dated.enumerated() {
            let day = calendar.dateComponents([.year, .month, .day], from: snapshot.date)
            let keep = index < historyRecentCount || (snapshot.date >= cutoff && keptDays.insert(day).inserted)
            if index < historyRecentCount { keptDays.insert(day) }
            if !keep { try? FileManager.default.removeItem(at: snapshot.url) }
        }
    }

    func addBook(_ book: Book) throws {
        guard library != nil else { throw LibraryStorageError.unavailable }
        let source = URL(fileURLWithPath: book.filePath)
        let destination = directory.appendingPathComponent(book.id.uuidString).appendingPathExtension(source.pathExtension.lowercased())
        try FileManager.default.copyItem(at: source, to: destination)
        var stored = book
        stored.filePath = destination.path
        do { try persist(books + [stored]) }
        catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    func updateBook(_ book: Book) {
        guard let index = books.firstIndex(where: { $0.id == book.id }) else { return }
        var updated = books
        updated[index] = book
        do { try persist(updated) }
        catch { errorMessage = "Could not save changes: \(error.localizedDescription)" }
    }

    var projectNames: [String] {
        Set((library?.projectNames ?? []) + books.flatMap { Array($0.research.projects.keys) }).sorted()
    }
    var smartCollections: [ResearchSmartCollection] { library?.smartCollections ?? [] }

    func saveSmartCollection(_ collection: ResearchSmartCollection) {
        do {
            try persist(books) { snapshot in
                var saved = snapshot.smartCollections ?? []
                saved.removeAll { $0.name.localizedCaseInsensitiveCompare(collection.name) == .orderedSame }
                saved.append(collection)
                snapshot.smartCollections = saved
            }
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    func removeSmartCollection(_ id: UUID) {
        do {
            try persist(books) { $0.smartCollections?.removeAll { $0.id == id } }
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    func addToProject(_ name: String, ids: Set<UUID>) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var updated = books
        for index in updated.indices where ids.contains(updated[index].id) {
            updated[index].research.projects[name] = updated[index].research.projects[name] ?? .inbox
        }
        do {
            try persist(updated) { snapshot in
                snapshot.projectNames = Array(Set((snapshot.projectNames ?? []) + [name])).sorted()
            }
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    func collectionInfo(_ name: String) -> CollectionInfo {
        library?.collectionInfo?[name] ?? CollectionInfo()
    }

    func createCollection(_ name: String, info: CollectionInfo, adding ids: Set<UUID> = []) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        guard !projectNames.contains(where: { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            errorMessage = "A collection named “\(name)” already exists."
            return
        }
        var updated = books
        for index in updated.indices where ids.contains(updated[index].id) {
            updated[index].research.projects[name] = .inbox
        }
        do {
            try persist(updated) { snapshot in
                snapshot.projectNames = Array(Set((snapshot.projectNames ?? []) + [name])).sorted()
                snapshot.collectionInfo = (snapshot.collectionInfo ?? [:]).merging([name: info]) { _, new in new }
            }
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    func setCollectionInfo(_ info: CollectionInfo, for name: String) {
        do {
            try persist(books) { snapshot in
                snapshot.collectionInfo = (snapshot.collectionInfo ?? [:]).merging([name: info]) { _, new in new }
            }
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    /// Renames a collection everywhere it is referenced: book memberships, collection details,
    /// and saved smart collections. Reading stages are preserved.
    @discardableResult
    func renameCollection(_ old: String, to new: String) -> Bool {
        let new = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty, new != old else { return false }
        if projectNames.contains(where: { $0 != old && $0.localizedCaseInsensitiveCompare(new) == .orderedSame }) {
            errorMessage = "A collection named “\(new)” already exists."
            return false
        }
        var updated = books
        for index in updated.indices {
            if let stage = updated[index].research.projects.removeValue(forKey: old) {
                updated[index].research.projects[new] = stage
            }
        }
        do {
            try persist(updated) { snapshot in
                snapshot.projectNames = ((snapshot.projectNames ?? []).filter { $0 != old } + [new]).sorted()
                if let info = snapshot.collectionInfo?.removeValue(forKey: old) { snapshot.collectionInfo?[new] = info }
                Self.renameCollectionReferences(in: &snapshot, from: old, to: new)
            }
            errorMessage = nil
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// Removes the collection and its memberships. Books and files remain in the library.
    func deleteCollection(_ name: String) {
        var updated = books
        for index in updated.indices { updated[index].research.projects.removeValue(forKey: name) }
        do {
            try persist(updated) { snapshot in
                snapshot.projectNames?.removeAll { $0 == name }
                snapshot.collectionInfo?.removeValue(forKey: name)
                Self.renameCollectionReferences(in: &snapshot, from: name, to: nil)
            }
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    /// Updates or clears references to a collection outside book memberships.
    private static func renameCollectionReferences(in snapshot: inout Library, from old: String, to new: String?) {
        if let entries = snapshot.notebooks?.removeValue(forKey: old), let new {
            snapshot.notebooks?[new] = entries
        }
        if var saved = snapshot.smartCollections {
            for index in saved.indices where saved[index].project == old { saved[index].project = new ?? "" }
            snapshot.smartCollections = saved
        }
    }

    func notebook(_ collection: String) -> [NotebookEntry] {
        library?.notebooks?[collection] ?? []
    }

    func saveNotebook(_ entries: [NotebookEntry], for collection: String) {
        guard !collection.isEmpty else { return }
        do {
            try persist(books) { snapshot in
                var notebooks = snapshot.notebooks ?? [:]
                notebooks[collection] = entries
                snapshot.notebooks = notebooks
            }
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    /// Appends passages not already in the notebook and returns how many were added.
    @discardableResult
    func addToNotebook(_ passages: [ResearchPassage], collection: String) -> Int {
        var entries = notebook(collection)
        var seen = Set(entries.map(\.signature))
        for passage in passages {
            let entry = NotebookEntry(passage)
            if seen.insert(entry.signature).inserted { entries.append(entry) }
        }
        let added = entries.count - notebook(collection).count
        if added > 0 { saveNotebook(entries, for: collection) }
        return errorMessage == nil ? added : 0
    }

    /// - Parameter verified: The records come from duplicate review, which also links records by
    ///   identical file contents, so they may merge even when their metadata differs.
    func mergeBooks(_ ids: Set<UUID>, keeping primaryID: UUID, verified: Bool = false) {
        guard ids.count > 1, ids.contains(primaryID), let primary = books.first(where: { $0.id == primaryID }) else { return }
        let others = books.filter { ids.contains($0.id) && $0.id != primaryID }
        // Records may be linked through each other (A–B by DOI, B–C by title) rather than all to
        // the primary, so require every record to be reachable from it.
        var reached = [primary]
        var remaining = others
        while let index = remaining.firstIndex(where: { other in reached.contains { ResearchUtilities.isPossibleDuplicate($0, other) } }) {
            reached.append(remaining.remove(at: index))
        }
        guard verified || remaining.isEmpty else {
            errorMessage = "These sources do not have matching identifiers or titles and authors. Review them before merging."
            return
        }
        let merged = ResearchUtilities.merge(primary, others: others)
        let updated = books.compactMap { book -> Book? in
            if book.id == primaryID { return merged }
            return ids.contains(book.id) ? nil : book
        }
        do { try persist(updated); errorMessage = nil }
        catch { errorMessage = error.localizedDescription }
    }

    func updateBooks(_ replacements: [Book]) {
        let byID = Dictionary(replacements.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        do {
            try persist(books.map { byID[$0.id] ?? $0 })
            errorMessage = nil
        } catch { errorMessage = "Could not save changes: \(error.localizedDescription)" }
    }

    /// Removes catalog entries only; files stay in the library folder, as with a single removal.
    func removeBooks(_ ids: Set<UUID>) {
        do {
            try persist(books.filter { !ids.contains($0.id) })
            errorMessage = nil
        } catch { errorMessage = "Could not remove sources: \(error.localizedDescription)" }
    }

    func removeBook(_ book: Book) {
        do { try persist(books.filter { $0.id != book.id }) }
        catch { errorMessage = "Could not remove book: \(error.localizedDescription)" }
    }
}
