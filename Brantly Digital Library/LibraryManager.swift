import Foundation
import ImageIO
import Observation
import OSLog
import UniformTypeIdentifiers

nonisolated enum LibraryStorageError: LocalizedError {
    case changed, invalidPath, destinationNotEmpty, unavailable, libraryExists
    var errorDescription: String? {
        switch self {
        case .changed: "The synced catalog changed while this operation was running. Reload the library and try again."
        case .invalidPath: "The catalog contains a file path outside its library folder."
        case .destinationNotEmpty: "Choose an empty folder for a library copy. To use an existing library, choose Open library folder."
        case .unavailable: "The library is unavailable. Reconnect its folder before making changes."
        case .libraryExists: "This folder already contains a library. To use it, choose Open library folder."
        }
    }
}

@MainActor @Observable
final class LibraryManager {
    private(set) var books: [Book] = []
    private(set) var directory: URL
    private(set) var libraryID: UUID?
    /// The latest problem to show. Every message is also logged, since it may be dismissed.
    var errorMessage: String? {
        didSet {
            if let errorMessage, errorMessage != oldValue { AppLog.storage.error("\(errorMessage, privacy: .public)") }
        }
    }
    private var library: Library?
    private var loadedCatalog: Data?
    private var scopedURLs: [URL] = []
    /// Recently shown covers, so scrolling back does not read them from disk again.
    @ObservationIgnored private let coverCache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        #if os(iOS)
        cache.countLimit = 80
        cache.totalCostLimit = 24 * 1_024 * 1_024
        #else
        cache.countLimit = 200
        cache.totalCostLimit = 64 * 1_024 * 1_024
        #endif
        return cache
    }()
    /// Downsampled shelf images are cached separately so a grid never retains hundreds of
    /// full-resolution covers, particularly under iPad memory pressure.
    @ObservationIgnored private let coverThumbnailCache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        #if os(iOS)
        cache.countLimit = 120
        cache.totalCostLimit = 32 * 1_024 * 1_024
        #else
        cache.countLimit = 300
        cache.totalCostLimit = 96 * 1_024 * 1_024
        #endif
        return cache
    }()
    /// Whether the catalog as loaded has already been copied to History in this session.
    private var loadedSnapshotArchived = false
    /// Each record's JSON as last written, so a save re-encodes only the records that changed.
    @ObservationIgnored private var encodedBooks: [UUID: (book: Book, json: Data)] = [:]
    @ObservationIgnored private var prepareTask: Task<Void, Never>?
    /// The records of the last catalog read, so the next read decodes only records that changed.
    @ObservationIgnored private(set) var recordCache: CatalogRecordCache?
    /// When this session last copied a saved catalog to History.
    @ObservationIgnored private var lastHistorySnapshot: Date?
    /// The shortest time, in seconds, between History copies of saved catalogs.
    @ObservationIgnored var historySnapshotInterval: TimeInterval = 300
    /// Record edits shown on screen but not yet written to the catalog.
    @ObservationIgnored private(set) var hasUnsavedEdits = false
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?
    /// How long record edits wait for more edits before they are saved together.
    static let editSaveDelay = Duration.milliseconds(600)
    private let remembersLocation: Bool
    private static let bookmarkKey = "libraryFolderBookmark"

    /// The library kept in the app's own storage when no other folder is chosen.
    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BrantlyLibrary/Default Library", isDirectory: true)
    }

    /// False when the library could not be loaded, such as when its folder was deleted, and
    /// while it is still being read.
    var isAvailable: Bool { library != nil }
    /// True while a catalog is being read in the background.
    private(set) var isLoading = false
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    /// - Parameter loadsInBackground: Read an existing catalog on a background task rather than
    ///   before returning; `isLoading` is true until it is loaded. The app opens this way.
    init(directory: URL? = nil, loadsInBackground: Bool = false) {
        remembersLocation = directory == nil
        self.directory = directory ?? Self.defaultDirectory
        let failure = "Could not load your library"
        do {
            if directory == nil, let bookmark = UserDefaults.standard.data(forKey: Self.bookmarkKey) {
                var stale = false
                let saved = try SecurityScopedBookmark.resolve(bookmark, isStale: &stale)
                if saved.startAccessingSecurityScopedResource() { scopedURLs.append(saved) }
                self.directory = saved
                if stale { try remember(saved) }
                // Never recreate a shared catalog when its folder is offline or not downloaded.
                if loadsInBackground {
                    loadInBackground(failure: failure)
                } else {
                    try load(from: saved, createIfMissing: false)
                }
            } else {
                try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
                let exists = FileManager.default.fileExists(atPath: self.directory.appendingPathComponent("catalog.json").path)
                if loadsInBackground && exists {
                    loadInBackground(failure: failure)
                } else {
                    try load(from: self.directory, createIfMissing: true)
                }
            }
        } catch {
            errorMessage = "\(failure): \(error.localizedDescription)"
        }
        // Edits waiting to be grouped into one save must still be written when the app quits.
        terminationObserver = NotificationCenter.default.addObserver(forName: .appWillTerminate, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushPendingSave() }
        }
    }

    isolated deinit {
        pendingSave?.cancel()
        if let terminationObserver { NotificationCenter.default.removeObserver(terminationObserver) }
        for url in scopedURLs { url.stopAccessingSecurityScopedResource() }
    }

    /// Writes record edits that are waiting to be saved together. Call before anything that
    /// depends on the catalog on disk being current, such as the app becoming inactive.
    func flushPendingSave() {
        pendingSave?.cancel()
        pendingSave = nil
        guard hasUnsavedEdits else { return }
        do { try persist(books) }
        catch { errorMessage = "Could not save changes: \(error.localizedDescription)" }
    }

    /// Saves shortly after the last of a run of edits, such as clicking through star ratings.
    private func scheduleSave() {
        hasUnsavedEdits = true
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: Self.editSaveDelay)
            guard !Task.isCancelled else { return }
            self?.flushPendingSave()
        }
    }

    nonisolated private static func decode(_ data: Data, at root: URL) throws -> Library {
        try decode(data, at: root, reusing: nil).library
    }

    /// Decodes a catalog and resolves its paths against the library folder.
    /// - Parameter cache: Records from an earlier read to reuse where their JSON is unchanged, or
    ///   nil to decode everything without making a cache for the next read.
    nonisolated private static func decode(_ data: Data, at root: URL, reusing cache: CatalogRecordCache?) throws -> (library: Library, cache: CatalogRecordCache?) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let (stored, nextCache) = try CatalogRecords.decode(data, reusing: cache, decoder: decoder)
        return (try resolved(stored, at: root), nextCache)
    }

    /// Turns the paths of a catalog as stored into full paths inside the library folder, after
    /// checking that none leads outside it, and notes which records have a stored cover.
    nonisolated private static func resolved(_ stored: Library, at root: URL) throws -> Library {
        var snapshot = stored
        // Computed once: resolving it per book was a large part of loading a big library.
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        let storedCovers = Self.storedCoverIDs(in: root)
        snapshot.books = try snapshot.books.map { book in
            var resolved = book
            // Legacy catalogs used absolute paths. Managed files already have UUID names.
            // Reference-only records have no file and keep an empty path.
            var filePath = ""
            if book.hasFile {
                let relative = book.filePath.hasPrefix("/")
                    ? String(book.filePath.split(separator: "/").last ?? "")
                    : book.filePath
                if let quick = Self.plainFilePath(base: base, name: relative) {
                    filePath = quick
                } else {
                    let file = root.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
                    guard file.path.hasPrefix(base) else { throw LibraryStorageError.invalidPath }
                    filePath = file.path
                }
            }
            for attachment in book.alternateDocuments {
                let plain = Self.plainFilePath(base: base, name: attachment.filename) != nil
                guard plain || (
                    attachment.filename == URL(fileURLWithPath: attachment.filename).lastPathComponent
                        && !attachment.filename.hasPrefix(".")
                        && root.appendingPathComponent(attachment.filename).resolvingSymlinksInPath().path.hasPrefix(base)
                ) else { throw LibraryStorageError.invalidPath }
            }
            resolved.filePath = filePath
            // Covers live beside the catalog and are read when shown; older catalogs still carry
            // them inline until the next save moves them out.
            resolved.coverIsStored = storedCovers.contains(book.id.uuidString)
            return resolved
        }
        snapshot.pathString = root.path
        return snapshot
    }

    /// The IDs of records with a cover file, from one listing of the Covers folder, including
    /// covers in the cloud that are not on this device yet.
    nonisolated private static func storedCoverIDs(in root: URL) -> Set<String> {
        let covers = root.appendingPathComponent("Covers", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: covers.path)) ?? []
        var ids = Set<String>(minimumCapacity: names.count)
        for var name in names {
            // Older iCloud Drive versions list a file that is not downloaded as ".Name.icloud".
            if name.hasPrefix("."), name.hasSuffix(".icloud") { name = String(name.dropFirst().dropLast(7)) }
            if name.hasSuffix(".cover") { ids.insert(String(name.dropLast(6))) }
        }
        return ids
    }

    /// The record's cover image, read from the Covers folder when it is not already in memory.
    /// Returns nil for a cover that is still in the cloud, and asks for it to be downloaded.
    func coverData(for book: Book) async -> Data? {
        if let data = book.coverData { return data }
        guard book.coverIsStored else { return nil }
        let url = Self.coverURL(for: book.id, in: directory)
        if let cached = coverCache.object(forKey: url.path as NSString) { return cached as Data }
        let data = await Task.detached(priority: .userInitiated) { () -> Data? in
            if !CloudFile.isLocal(url) { try? await CloudFile.ensureLocal(url) }
            return try? Data(contentsOf: url)
        }.value
        if let data { coverCache.setObject(data as NSData, forKey: url.path as NSString, cost: data.count) }
        return data
    }

    /// A cloud-aware, downsampled cover suitable for shelves and cards.
    func coverThumbnailData(for book: Book, maxPixelSize: Int = 480) async -> Data? {
        let url = Self.coverURL(for: book.id, in: directory)
        let key = "\(url.path)#\(maxPixelSize)#\(coverRevision)#\(book.coverData?.hashValue ?? 0)" as NSString
        if let cached = coverThumbnailCache.object(forKey: key) { return cached as Data }
        guard let source = await coverData(for: book) else { return nil }
        let thumbnail = await Task.detached(priority: .utility) {
            Self.downsampledImageData(source, maxPixelSize: maxPixelSize)
        }.value ?? source
        coverThumbnailCache.setObject(thumbnail as NSData, forKey: key, cost: thumbnail.count)
        return thumbnail
    }

    nonisolated private static func downsampledImageData(_ data: Data, maxPixelSize: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.84] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    /// Changes whenever covers are written, so views showing a replaced cover read it again.
    private(set) var coverRevision = 0

    /// Identifies the cover a view shows; use it as the `task` ID that loads the image.
    func coverKey(for book: Book) -> [Int] {
        [book.id.hashValue, book.coverIsStored ? 1 : 0, book.coverData?.hashValue ?? 0, coverRevision]
    }

    /// The record with its stored cover read into `coverData`, for operations that copy a cover
    /// from one record to another.
    func withLoadedCover(_ book: Book) -> Book {
        guard book.coverData == nil, book.coverIsStored else { return book }
        var loaded = book
        loaded.coverData = try? Data(contentsOf: Self.coverURL(for: book.id, in: directory))
        return loaded
    }

    /// The full path of a plain file name directly inside the library folder, worked out from the
    /// text alone. Returns nil for anything unusual (folders, dot-names, or a symbolic link, which
    /// could point outside the library), which then takes the slower, thorough check.
    nonisolated private static func plainFilePath(base: String, name: String) -> String? {
        guard !name.isEmpty, !name.contains("/"), !name.hasPrefix(".") else { return nil }
        let path = base + name
        var info = stat()
        if lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFLNK { return nil }
        return path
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
            // Keep image bytes out of catalog.json so each save and History snapshot stays small.
            // Only covers not yet written are in memory; saved ones are already in Covers.
            if let cover = book.coverData { covers.append((Self.coverURL(for: book.id, in: root), cover)) }
            return try Self.portable(book, base: base)
        }
        return EncodedCatalog(data: try encodeCatalog(portable), covers: covers)
    }

    /// Waits until every loaded record's JSON is ready for quick saves.
    func finishPreparingSaves() async { await prepareTask?.value }

    /// The record as catalog.json stores it: a path relative to the library folder and no cover.
    /// - Parameter base: The library folder's resolved path, ending in "/".
    nonisolated private static func portable(_ book: Book, base: String) throws -> Book {
        var stored = book
        if book.hasFile {
            let remainder = book.filePath.hasPrefix(base) ? String(book.filePath.dropFirst(base.count)) : ""
            if !remainder.isEmpty, !remainder.contains("/"), !remainder.hasPrefix(".") {
                // Already a checked path inside the library, as every loaded book is.
                stored.filePath = remainder
            } else {
                let path = URL(fileURLWithPath: book.filePath).standardizedFileURL.resolvingSymlinksInPath().path
                guard path.hasPrefix(base) else { throw LibraryStorageError.invalidPath }
                stored.filePath = String(path.dropFirst(base.count))
            }
        }
        stored.coverData = nil
        return stored
    }

    /// Encodes the loaded records after a library opens, so the first save is as quick as later ones.
    private func prepareEncodedBooks() {
        prepareTask?.cancel()
        let books = books
        let base = directory.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        prepareTask = Task { [weak self] in
            // Encoded on a background task, so it neither stalls the app nor waits behind it.
            let encoded = await Task.detached(priority: .utility) { () -> [UUID: (book: Book, json: Data)] in
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.sortedKeys]
                var encoded: [UUID: (book: Book, json: Data)] = [:]
                encoded.reserveCapacity(books.count)
                for book in books {
                    guard let stored = try? Self.portable(book, base: base),
                          let json = try? encoder.encode(stored) else { continue }
                    encoded[book.id] = (stored, json)
                }
                return encoded
            }.value
            guard let self, !Task.isCancelled else { return }
            // A save made meanwhile has already stored current JSON for the records it wrote.
            self.encodedBooks.merge(encoded) { current, _ in current }
        }
    }

    /// Encodes the catalog exactly as `JSONEncoder` would, reusing the JSON of unchanged records.
    /// Encoding every record was most of the cost of saving a large library after a single edit.
    private func encodeCatalog(_ portable: Library) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        var shell = portable
        shell.books = []
        let head = try encoder.encode(shell)
        // With sorted keys, "books" is the first key, so the records go right after this prefix.
        let opening = Data(#"{"books":["#.utf8)
        guard head.starts(with: opening + Data("]".utf8)) else { return try encoder.encode(portable) }

        var cache: [UUID: (book: Book, json: Data)] = [:]
        cache.reserveCapacity(portable.books.count)
        var data = opening
        for (index, book) in portable.books.enumerated() {
            let json: Data
            if let cached = encodedBooks[book.id], cached.book == book {
                json = cached.json
            } else {
                json = try encoder.encode(book)
            }
            cache[book.id] = (book, json)
            if index > 0 { data.append(UInt8(ascii: ",")) }
            data.append(json)
        }
        data.append(head.dropFirst(opening.count))
        encodedBooks = cache
        return data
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
            coverCache.setObject(cover.data as NSData, forKey: cover.url.path as NSString, cost: cover.data.count)
        }
        if !written.isEmpty { coverRevision += 1 }
        return written
    }

    /// Drops cover bytes that are now in the Covers folder, so records in memory stay small.
    private static func releasingWrittenCovers(_ snapshot: Library) -> Library {
        var released = snapshot
        for index in released.books.indices where released.books[index].coverData != nil {
            released.books[index].coverData = nil
            released.books[index].coverIsStored = true
        }
        return released
    }

    private func load(from root: URL, createIfMissing: Bool) throws {
        // Save waiting edits into the current library before replacing what is in memory.
        flushPendingSave()
        let catalog = root.appendingPathComponent("catalog.json")
        let snapshot: Library
        let data: Data?
        var cache: CatalogRecordCache?
        if FileManager.default.fileExists(atPath: catalog.path) {
            data = try CloudFile.coordinatedData(at: catalog)
            (snapshot, cache) = try Self.decode(data ?? Data(), at: root, reusing: recordCache ?? CatalogRecordCache())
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
        apply(snapshot, data: data, from: root, cache: cache)
    }

    /// Makes a read catalog the one in use.
    /// - Parameter cache: The catalog's records as stored, from reading it; nil for a new catalog.
    private func apply(_ snapshot: Library, data: Data?, from root: URL, cache: CatalogRecordCache?) {
        directory = root
        library = snapshot
        libraryID = snapshot.id
        loadedCatalog = data
        loadedSnapshotArchived = false
        lastHistorySnapshot = nil
        books = snapshot.books
        errorMessage = nil
        AppLog.storage.debug("Loaded catalog: \(snapshot.books.count) records, \(cache.map { $0.decodedCount } ?? snapshot.books.count) decoded")
        recordCache = cache
        if let cache, !cache.isEmpty {
            // The catalog's own JSON for each record is what a save would write for it.
            prepareTask?.cancel()
            prepareTask = nil
            encodedBooks = cache.encoded
        } else {
            prepareEncodedBooks()
        }
    }

    /// Reads and decodes a catalog away from the main thread; decoding a large one takes a
    /// noticeable fraction of a second.
    /// - Parameter cache: Records from the last read; only records whose JSON differs are decoded.
    nonisolated private static func readCatalog(at root: URL, reusing cache: CatalogRecordCache) async throws -> (data: Data, library: Library, cache: CatalogRecordCache?) {
        try await Task.detached(priority: .userInitiated) {
            let data = try CloudFile.coordinatedData(at: root.appendingPathComponent("catalog.json"))
            let (library, nextCache) = try decode(data, at: root, reusing: cache)
            return (data, library, nextCache)
        }.value
    }

    /// Reads the current library's catalog in the background and loads it, unless the library
    /// changed while it was being read.
    /// - Parameter failure: Introduces the error message if the catalog cannot be read.
    private func loadInBackground(failure: String) {
        guard loadTask == nil else { return }
        flushPendingSave()
        isLoading = true
        let root = directory
        let catalogBefore = loadedCatalog
        let cache = recordCache ?? CatalogRecordCache()
        loadTask = Task {
            defer {
                isLoading = false
                loadTask = nil
            }
            do {
                let (data, snapshot, nextCache) = try await Self.readCatalog(at: root, reusing: cache)
                // Another library was opened meanwhile.
                guard directory == root else { return }
                if hasUnsavedEdits || loadedCatalog != catalogBefore {
                    // Edits were made while reading. Saving merges them with what is on disk,
                    // which brings in the other device's changes as well.
                    flushPendingSave()
                    return
                }
                apply(snapshot, data: data, from: root, cache: nextCache)
            } catch {
                errorMessage = "\(failure): \(error.localizedDescription)"
            }
        }
    }

    /// Reloads the catalog from disk without stalling the app, such as after another device
    /// changed it.
    func reloadInBackground() async {
        loadInBackground(failure: "Could not reload the library")
        await waitUntilLoaded()
    }

    /// Returns once a catalog being read in the background has been loaded.
    func waitUntilLoaded() async {
        await loadTask?.value
    }

    /// True when `data` differs from the catalog this session last loaded or saved, meaning
    /// another device has changed it.
    func catalogDiffers(from data: Data) -> Bool { data != loadedCatalog }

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
        let data = try SecurityScopedBookmark.data(for: root)
        UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
    }

    func openLibrary(at root: URL) throws {
        let accessed = root.startAccessingSecurityScopedResource()
        do {
            // Validate before changing either the current library or its saved bookmark.
            _ = try Self.decode(CloudFile.coordinatedData(at: root.appendingPathComponent("catalog.json")), at: root)
            try remember(root)
            try load(from: root, createIfMissing: false)
            if accessed { scopedURLs.append(root) }
        } catch {
            if accessed { root.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    /// Creates an empty library in a folder that does not already hold one, and switches to it.
    /// The current library is left untouched.
    func createLibrary(at root: URL) throws {
        let accessed = root.startAccessingSecurityScopedResource()
        do {
            let catalog = root.appendingPathComponent("catalog.json")
            guard !FileManager.default.fileExists(atPath: catalog.path) else { throw LibraryStorageError.libraryExists }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let encoded = try encode(Library(name: "My Library", pathString: root.path, books: []), at: root)
            try writeNewCatalog(encoded.data, to: catalog)
            try remember(root)
            try load(from: root, createIfMissing: false)
            if accessed { scopedURLs.append(root) }
        } catch {
            if accessed { root.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    /// Uses the library in the app's own storage, creating it if needed, and forgets any other folder.
    /// An existing library there is opened as it is, never replaced.
    func useLibraryOnThisMac() throws {
        let root = Self.defaultDirectory
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try load(from: root, createIfMissing: true)
        if remembersLocation { UserDefaults.standard.removeObject(forKey: Self.bookmarkKey) }
    }

    func copyLibrary(to root: URL) throws {
        flushPendingSave()
        guard var snapshot = library else { throw LibraryStorageError.unavailable }
        let accessed = root.startAccessingSecurityScopedResource()
        defer { if accessed { root.stopAccessingSecurityScopedResource() } }
        guard try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]).isEmpty else {
            throw LibraryStorageError.destinationNotEmpty
        }
        guard try Data(contentsOf: directory.appendingPathComponent("catalog.json")) == loadedCatalog else { throw LibraryStorageError.changed }
        var created: [URL] = []
        do {
            // Saved covers are not in memory, so copy their files; unsaved ones are written below.
            let coverFolder = root.appendingPathComponent("Covers", isDirectory: true)
            var madeCoverFolder = false
            for book in books where book.coverIsStored && book.coverData == nil {
                let source = Self.coverURL(for: book.id, in: directory)
                guard FileManager.default.fileExists(atPath: source.path) else { continue }
                if !madeCoverFolder {
                    try FileManager.default.createDirectory(at: coverFolder, withIntermediateDirectories: true)
                    created.append(coverFolder)
                    madeCoverFolder = true
                }
                let destination = Self.coverURL(for: book.id, in: root)
                try FileManager.default.copyItem(at: source, to: destination)
                created.append(destination)
            }
            snapshot.books = try books.map { book in
                guard book.hasFile else { return book }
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

    /// Writes the catalog. Every caller builds `updated` from `books`, so waiting record edits are
    /// saved along with it.
    private func persist(_ updated: [Book], configure: ((inout Library) -> Void)? = nil) throws {
        pendingSave?.cancel()
        pendingSave = nil
        guard var snapshot = library else { throw LibraryStorageError.unavailable }
        snapshot.books = updated
        configure?(&snapshot)
        let catalog = directory.appendingPathComponent("catalog.json")
        let history = directory.appendingPathComponent("History", isDirectory: true)
        var coordinationError: NSError?
        var writeError: Error?
        var savedSnapshot = snapshot
        var savedData = Data()
        var wroteHistory = false
        var mergedCache: CatalogRecordCache?
        let now = Date()
        // The catalog itself always holds the newest state, and the state it replaces at the start
        // of a session or from another Mac is always kept. Other snapshots are spaced out, since
        // each is a full copy of the catalog that has to sync.
        let historyDue = lastHistorySnapshot.map { now.timeIntervalSince($0) >= historySnapshotInterval } ?? true
        NSFileCoordinator().coordinate(writingItemAt: catalog, options: .forReplacing, error: &coordinationError) { url in
            do {
                let currentData = try Data(contentsOf: url)
                if let loadedCatalog, currentData != loadedCatalog {
                    // Both catalogs share most records with the last one read, so few need decoding.
                    let cache = recordCache ?? CatalogRecordCache()
                    let base = try Self.decode(loadedCatalog, at: directory, reusing: cache).library
                    let (remote, remoteCache) = try Self.decode(currentData, at: directory, reusing: cache)
                    mergedCache = remoteCache
                    savedSnapshot = Self.mergedCatalog(base: base, local: snapshot, remote: remote)
                    let conflicts = savedSnapshot.books.count { $0.conflictOf != nil } - snapshot.books.count { $0.conflictOf != nil }
                    AppLog.storage.notice("Merged catalog changes from another device; \(max(conflicts, 0)) new conflict copies")
                }
                let encoded = try encode(savedSnapshot, at: directory)
                savedData = encoded.data
                try writeCovers(encoded.covers)
                var snapshots: [Data] = []
                if let loadedCatalog, !loadedSnapshotArchived { snapshots.append(loadedCatalog) }
                if currentData != loadedCatalog { snapshots.append(currentData) }
                if historyDue { snapshots.append(savedData) }
                if !snapshots.isEmpty {
                    try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
                    for data in snapshots {
                        try data.write(to: history.appendingPathComponent(UUID().uuidString + ".json"), options: .atomic)
                    }
                    wroteHistory = true
                }
                try savedData.write(to: url, options: .atomic)
            } catch { writeError = error }
        }
        if let coordinationError { throw coordinationError }
        if let writeError { throw writeError }
        AppLog.storage.debug("Saved catalog: \(savedSnapshot.books.count) records, \(savedData.count) bytes, \(Date().timeIntervalSince(now) * 1000, format: .fixed(precision: 0)) ms")
        loadedSnapshotArchived = true
        if let mergedCache { recordCache = mergedCache }
        if historyDue { lastHistorySnapshot = now }
        if wroteHistory { Self.pruneHistory(in: history) }
        loadedCatalog = savedData
        hasUnsavedEdits = false
        let released = Self.releasingWrittenCovers(savedSnapshot)
        library = released
        books = released.books
    }

    /// Three-way merges a catalog changed on another Mac. Independent record changes combine.
    /// When both Macs changed the same record, the remote version is retained as a conflict copy
    /// instead of silently discarding either person's work.
    private static func mergedCatalog(base: Library, local: Library, remote: Library) -> Library {
        var merged = remote
        let baseBooks = Dictionary(uniqueKeysWithValues: base.books.map { ($0.id, $0) })
        let localBooks = Dictionary(uniqueKeysWithValues: local.books.map { ($0.id, $0) })
        let remoteBooks = Dictionary(uniqueKeysWithValues: remote.books.map { ($0.id, $0) })
        let ids = Set(baseBooks.keys).union(localBooks.keys).union(remoteBooks.keys)
        var books: [Book] = []
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let same = { (first: Book?, second: Book?) in storedIdentically(first, second, encoder: encoder) }

        for id in ids.sorted(by: { $0.uuidString < $1.uuidString }) {
            let original = baseBooks[id]
            let localBook = localBooks[id]
            let remoteBook = remoteBooks[id]
            if same(localBook, original) {
                if let remoteBook { books.append(remoteBook) }
            } else if same(remoteBook, original) {
                if let localBook { books.append(localBook) }
            } else if same(localBook, remoteBook) {
                if let localBook { books.append(localBook) }
            } else if let localBook, let remoteBook {
                books.append(localBook)
                var conflict = remoteBook
                conflict.id = UUID()
                conflict.conflictOf = id
                conflict.title += " — Conflict from another Mac"
                books.append(conflict)
            } else {
                // A deletion racing with an edit keeps the edited record to avoid data loss.
                if let changed = localBook ?? remoteBook { books.append(changed) }
            }
        }
        merged.books = books
        merged.projectNames = Array(Set((remote.projectNames ?? []) + (local.projectNames ?? []))).sorted()
        merged.collectionInfo = (remote.collectionInfo ?? [:]).merging(local.collectionInfo ?? [:]) { _, local in local }

        var smart = Dictionary(uniqueKeysWithValues: (remote.smartCollections ?? []).map { ($0.id, $0) })
        for item in local.smartCollections ?? [] { smart[item.id] = item }
        merged.smartCollections = smart.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        var notebooks = remote.notebooks ?? [:]
        for (name, localEntries) in local.notebooks ?? [:] {
            var entries = Dictionary(uniqueKeysWithValues: (notebooks[name] ?? []).map { ($0.id, $0) })
            for entry in localEntries { entries[entry.id] = entry }
            notebooks[name] = entries.values.sorted { $0.added < $1.added }
        }
        merged.notebooks = notebooks
        return merged
    }

    /// Whether two versions of a record would be saved the same way. A record in memory can hold
    /// more than the catalog keeps, such as fractions of a second in a date set this session,
    /// and that difference alone must not count as an edit when merging.
    nonisolated private static func storedIdentically(_ first: Book?, _ second: Book?, encoder: JSONEncoder) -> Bool {
        guard let first, let second else { return first == nil && second == nil }
        if first == second { return true }
        guard let firstJSON = try? encoder.encode(first), let secondJSON = try? encoder.encode(second) else { return false }
        return firstJSON == secondJSON
    }

    func resolveConflict(originalID: UUID, conflictID: UUID, using resolved: Book) {
        guard books.contains(where: { $0.id == originalID }), books.contains(where: { $0.id == conflictID }) else { return }
        var replacement = resolved
        replacement.id = originalID
        replacement.conflictOf = nil
        do {
            try persist(books.filter { $0.id != originalID && $0.id != conflictID } + [replacement])
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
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
        try addBooks([book])
    }

    /// Adds records in one catalog save. Files are copied into the library; reference-only
    /// records (empty `filePath`) are stored as metadata. Nothing is kept if the save fails.
    /// - Parameter extraFiles: More formats of the same book (an EPUB beside a PDF), keyed by the
    ///   new or existing record they belong to. Each is copied in and listed as another version.
    func addBooks(_ newBooks: [Book], attaching extraFiles: [UUID: [URL]] = [:]) throws {
        guard library != nil else { throw LibraryStorageError.unavailable }
        guard !newBooks.isEmpty || !extraFiles.isEmpty else { return }
        var copied: [URL] = []
        do {
            var stored = try newBooks.map { book -> Book in
                guard book.hasFile else { return book }
                let destination = try copyIntoLibrary(URL(fileURLWithPath: book.filePath), id: book.id)
                copied.append(destination)
                var stored = book
                stored.filePath = destination.path
                return stored
            }
            var existing = books
            for (id, files) in extraFiles {
                let versions = try files.map { file -> AlternateDocument in
                    guard let format = BookFormat(rawValue: file.pathExtension.uppercased()) else {
                        throw CocoaError(.fileReadUnsupportedScheme)
                    }
                    let versionID = UUID()
                    let destination = try copyIntoLibrary(file, id: versionID)
                    copied.append(destination)
                    return AlternateDocument(id: versionID, title: file.deletingPathExtension().lastPathComponent,
                                             filename: destination.lastPathComponent, format: format)
                }
                if let index = stored.firstIndex(where: { $0.id == id }) {
                    stored[index].alternateDocuments += versions
                } else if let index = existing.firstIndex(where: { $0.id == id }) {
                    existing[index].alternateDocuments += versions
                } else {
                    throw LibraryStorageError.unavailable
                }
            }
            try persist(existing + stored)
        } catch {
            for file in copied { try? FileManager.default.removeItem(at: file) }
            throw error
        }
    }

    private func copyIntoLibrary(_ source: URL, id: UUID) throws -> URL {
        let destination = directory.appendingPathComponent(id.uuidString).appendingPathExtension(source.pathExtension.lowercased())
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    /// Attaches a file to a record that has none, or replaces nothing: a record that already
    /// has a file keeps it and receives the new file as another version.
    func attachFile(_ source: URL, to id: UUID) throws {
        guard var book = books.first(where: { $0.id == id }) else { return }
        guard let format = BookFormat(rawValue: source.pathExtension.uppercased()) else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        if book.hasFile {
            let versionID = UUID()
            let destination = try copyIntoLibrary(source, id: versionID)
            book.alternateDocuments.append(AlternateDocument(id: versionID, title: source.deletingPathExtension().lastPathComponent,
                                                             filename: destination.lastPathComponent, format: format))
            do { try persist(books.map { $0.id == id ? book : $0 }) }
            catch { try? FileManager.default.removeItem(at: destination); throw error }
        } else {
            let destination = try copyIntoLibrary(source, id: id)
            book.filePath = destination.path
            book.format = format
            book.fileSize = size
            do { try persist(books.map { $0.id == id ? book : $0 }) }
            catch { try? FileManager.default.removeItem(at: destination); throw error }
        }
    }

    func updateBook(_ book: Book) {
        guard books.contains(where: { $0.id == book.id }) else { return }
        updateBooks([book])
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
        // A primary without a cover may take one from another record, whose cover is on disk.
        let merged = ResearchUtilities.merge(primary, others: primary.hasCover ? others : others.map(withLoadedCover))
        let updated = books.compactMap { book -> Book? in
            if book.id == primaryID { return merged }
            return ids.contains(book.id) ? nil : book
        }
        do { try persist(updated); errorMessage = nil }
        catch { errorMessage = error.localizedDescription }
    }

    /// Shows the edited records at once and saves them shortly after, together with any other
    /// edits made in the meantime. Use `flushPendingSave()` when the save must happen now.
    func updateBooks(_ replacements: [Book]) {
        guard library != nil else {
            errorMessage = "Could not save changes: \(LibraryStorageError.unavailable.localizedDescription)"
            return
        }
        let byID = Dictionary(replacements.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        books = books.map { byID[$0.id] ?? $0 }
        errorMessage = nil
        scheduleSave()
    }

    /// Re-runs category suggestions for records whose category or genre the user did not choose.
    /// - Parameter ids: The records to update; all records when nil.
    /// - Returns: The number of records whose category or genre changed.
    @discardableResult
    func resuggestAutomaticCategories(for ids: Set<UUID>? = nil) -> Int {
        let changed = books.filter { ids?.contains($0.id) ?? true }.compactMap { book -> Book? in
            let suggested = BookCategorySuggester.applySuggestions(to: book, clearingUnsupported: true)
            return suggested.category != book.category || suggested.genre != book.genre ? suggested : nil
        }
        if !changed.isEmpty {
            updateBooks(changed)
            flushPendingSave()
        }
        return errorMessage == nil ? changed.count : 0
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
