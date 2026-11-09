import AppKit
import CryptoKit
import Foundation
import Observation
import UniformTypeIdentifiers

/// Watches a folder for new books and PDFs and either imports them or queues them for review.
///
/// Files already handled are remembered across launches by path, size, and modification date,
/// and by a content fingerprint, so restarting the app, renaming a file, or copying it elsewhere
/// in the folder does not import it again.
@MainActor @Observable
final class WatchedFolderManager {
    enum ImportMode: String, CaseIterable, Identifiable {
        case review = "Review before importing"
        case automatic = "Import automatically"

        var id: Self { self }
    }

    private static let bookmarkKey = "watchedFolderBookmark"
    private static let enabledKey = "watchedFolderEnabled"
    private static let modeKey = "watchedFolderMode"
    private static let subfoldersKey = "watchedFolderSubfolders"
    private static let handledKeysKey = "watchedFolderHandledFiles"
    private static let handledHashesKey = "watchedFolderHandledHashes"

    private(set) var folderURL: URL?
    private(set) var status = "No watched folder selected."
    /// New files waiting for the user to review, in review mode.
    private(set) var pendingFiles: [URL] = []
    private(set) var errorMessage: String?

    var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Self.enabledKey) }
    }
    var importMode: ImportMode {
        didSet { defaults.set(importMode.rawValue, forKey: Self.modeKey) }
    }
    var includesSubfolders: Bool {
        didSet { defaults.set(includesSubfolders, forKey: Self.subfoldersKey) }
    }

    @ObservationIgnored private let defaults: UserDefaults

    @ObservationIgnored private var handledKeys: Set<String>
    @ObservationIgnored private var handledHashes: Set<String>
    /// Sizes from the previous scan; a file is ready once its size stops changing.
    @ObservationIgnored private var lastSizes: [String: Int64] = [:]
    @ObservationIgnored private var hashes: [URL: String] = [:]
    @ObservationIgnored private var accessedURL: URL?
    @ObservationIgnored private var isScanning = false

    /// - Parameter defaults: Where settings and the record of handled files are kept.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        importMode = ImportMode(rawValue: defaults.string(forKey: Self.modeKey) ?? "") ?? .review
        includesSubfolders = defaults.object(forKey: Self.subfoldersKey) as? Bool ?? true
        handledKeys = Set(defaults.stringArray(forKey: Self.handledKeysKey) ?? [])
        handledHashes = Set(defaults.stringArray(forKey: Self.handledHashesKey) ?? [])
        guard let data = defaults.data(forKey: Self.bookmarkKey) else { return }
        var stale = false
        if let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope],
                              relativeTo: nil, bookmarkDataIsStale: &stale) {
            beginAccess(url)
            folderURL = url
            status = isEnabled ? "Watching “\(url.lastPathComponent)”." : "Watched folder paused."
            if stale { try? saveBookmark(url) }
        } else {
            status = "The watched folder could not be found. Choose it again."
        }
    }

    isolated deinit {
        accessedURL?.stopAccessingSecurityScopedResource()
    }

    // MARK: Choosing

    /// Asks for a folder with a standard Open panel that can create folders.
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Watch Folder"
        panel.message = "Choose a folder, or click New Folder to make one. New books and PDFs added to it will be brought into your library."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try select(url)
        } catch {
            errorMessage = "Could not watch “\(url.lastPathComponent)”: \(error.localizedDescription)"
        }
    }

    func select(_ url: URL) throws {
        beginAccess(url)
        do {
            try saveBookmark(url)
        } catch {
            endAccess()
            throw error
        }
        folderURL = url
        lastSizes = [:]
        pendingFiles = []
        errorMessage = nil
        isEnabled = true
        status = "Watching “\(url.lastPathComponent)”."
    }

    /// Forgets the folder. Files it contains, and the record of what was imported, are kept.
    func stopWatching() {
        endAccess()
        defaults.removeObject(forKey: Self.bookmarkKey)
        folderURL = nil
        isEnabled = false
        pendingFiles = []
        errorMessage = nil
        status = "No watched folder selected."
    }

    // MARK: Scanning

    func run(importer: FileImporter, library: LibraryManager) async {
        while !Task.isCancelled {
            if isEnabled { await scan(importer: importer, library: library) }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    func scan(importer: FileImporter, library: LibraryManager) async {
        guard !isScanning, let folderURL, library.isAvailable else { return }
        isScanning = true
        defer { isScanning = false }
        let subfolders = includesSubfolders
        // Listing a large folder can take a moment; keep it off the main thread.
        let files = await Task.detached(priority: .utility) {
            Self.supportedFiles(in: folderURL, includingSubfolders: subfolders)
        }.value

        // Only files whose size has stopped changing are finished copying or downloading.
        var ready: [(url: URL, key: String)] = []
        var sizes: [String: Int64] = [:]
        for file in files {
            guard let key = Self.key(for: file, in: folderURL), let size = Self.size(of: file) else { continue }
            sizes[file.path] = size
            if lastSizes[file.path] == size, !handledKeys.contains(key), !pendingFiles.contains(file) {
                ready.append((file, key))
            }
        }
        lastSizes = sizes

        var newFiles: [URL] = []
        for (file, key) in ready {
            guard let hash = await Self.fingerprint(of: file) else { continue }
            if handledHashes.contains(hash) {
                // The same book renamed or copied elsewhere in the folder.
                handledKeys.insert(key)
            } else {
                hashes[file] = hash
                newFiles.append(file)
            }
        }
        saveHandled()

        if !newFiles.isEmpty {
            switch importMode {
            case .automatic:
                status = "Importing \(newFiles.count) new file\(newFiles.count == 1 ? "" : "s")…"
                await importer.importBooks(from: newFiles, into: library)
                markHandled(newFiles)
            case .review:
                pendingFiles += newFiles
            }
        }
        let waiting = pendingFiles.isEmpty ? "" : " \(pendingFiles.count) new file\(pendingFiles.count == 1 ? "" : "s") to review."
        status = "Watching “\(folderURL.lastPathComponent)” — last checked \(Date.now.formatted(date: .omitted, time: .shortened)).\(waiting)"
    }

    /// Records files as dealt with (imported, or reviewed and skipped) so they are not offered again.
    func markHandled(_ urls: [URL]) {
        guard let folderURL else { return }
        for url in urls {
            if let key = Self.key(for: url, in: folderURL) { handledKeys.insert(key) }
            if let hash = hashes.removeValue(forKey: url) { handledHashes.insert(hash) }
        }
        pendingFiles.removeAll { urls.contains($0) }
        saveHandled()
    }

    /// Skips the waiting files without importing them.
    func ignorePending() {
        markHandled(pendingFiles)
    }

    // MARK: Files

    nonisolated static func supportedFiles(in folder: URL, includingSubfolders: Bool) -> [URL] {
        let extensions = Set(BookFormat.allCases.map { $0.rawValue.lowercased() })
        var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
        if !includingSubfolders { options.insert(.skipsSubdirectoryDescendants) }
        guard let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey], options: options
        ) else { return [] }
        var files: [URL] = []
        while let url = enumerator.nextObject() as? URL {
            if extensions.contains(url.pathExtension.lowercased()),
               (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                files.append(url)
            }
        }
        return files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// Path within the folder, size, and modification time; changes if the file is replaced.
    nonisolated static func key(for file: URL, in folder: URL) -> String? {
        guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize else { return nil }
        let base = folder.standardizedFileURL.path
        let path = file.standardizedFileURL.path
        let relative = path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
        let modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0
        return "\(relative)|\(size)|\(Int(modified))"
    }

    nonisolated private static func size(of file: URL) -> Int64? {
        (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
    }

    /// SHA-256 of the file's contents, read in chunks off the main thread.
    nonisolated static func fingerprint(of file: URL) async -> String? {
        await Task.detached(priority: .utility) {
            guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            defer { try? handle.close() }
            var hasher = SHA256()
            while let chunk = try? handle.read(upToCount: 1_048_576), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }

    // MARK: Persistence

    private func saveHandled() {
        defaults.set(Array(handledKeys), forKey: Self.handledKeysKey)
        defaults.set(Array(handledHashes), forKey: Self.handledHashesKey)
    }

    private func saveBookmark(_ url: URL) throws {
        let data = try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        defaults.set(data, forKey: Self.bookmarkKey)
    }

    /// Keeps access to the folder open while it is watched, so queued files can be reviewed later.
    private func beginAccess(_ url: URL) {
        endAccess()
        if url.startAccessingSecurityScopedResource() { accessedURL = url }
    }

    private func endAccess() {
        accessedURL?.stopAccessingSecurityScopedResource()
        accessedURL = nil
    }
}
