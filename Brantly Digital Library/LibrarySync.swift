import Foundation
import Observation
import OSLog

/// What the file provider reports about a library folder's files.
nonisolated struct CloudSnapshot: Sendable, Equatable {
    /// Whether the folder is managed by iCloud Drive, so its sync state can be read.
    var isCloud = false
    var uploading = 0
    var downloading = 0
    /// Items that exist only in the cloud, not yet on this device.
    var cloudOnly = 0
    var hasConflicts = false
    var error: String?
}

extension CloudFile {
    /// Reads iCloud's upload and download state for the library's catalog, books, and covers.
    /// It lists the library folder and its Covers folder; it never reads file contents.
    nonisolated static func inspect(root: URL) -> CloudSnapshot {
        var snapshot = CloudSnapshot()
        snapshot.isCloud = root.path.contains("com~apple~CloudDocs")
        let keys: Set<URLResourceKey> = [
            .isUbiquitousItemKey, .ubiquitousItemIsUploadingKey, .ubiquitousItemIsDownloadingKey,
            .ubiquitousItemDownloadingStatusKey, .ubiquitousItemUploadingErrorKey,
            .ubiquitousItemDownloadingErrorKey, .ubiquitousItemHasUnresolvedConflictsKey
        ]
        let manager = FileManager.default
        var items: [URL] = []
        for folder in [root, root.appendingPathComponent("Covers", isDirectory: true)] {
            items += (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        }
        for item in items {
            guard let values = try? item.resourceValues(forKeys: keys), values.isUbiquitousItem == true else { continue }
            snapshot.isCloud = true
            let downloading = values.ubiquitousItemIsDownloading == true
            if values.ubiquitousItemIsUploading == true { snapshot.uploading += 1 }
            if downloading { snapshot.downloading += 1 }
            if !downloading, let status = values.ubiquitousItemDownloadingStatus, status == .notDownloaded {
                snapshot.cloudOnly += 1
            }
            if values.ubiquitousItemHasUnresolvedConflicts == true { snapshot.hasConflicts = true }
            if snapshot.error == nil {
                snapshot.error = (values.ubiquitousItemUploadingError ?? values.ubiquitousItemDownloadingError)?.localizedDescription
            }
        }
        return snapshot
    }
}

/// Tracks whether the library's files are in step with the cloud, and brings in changes made on
/// another device: on demand, when the app opens, and when it returns to the foreground.
@MainActor @Observable
final class LibrarySyncMonitor {
    enum State: Equatable {
        var isProblem: Bool { if case .problem = self { true } else { false } }
        case idle
        case working(String)
        case upToDate
        /// The library is not in iCloud Drive, so only reloading from disk is possible.
        case notTracked
        case problem(String)
    }

    private(set) var state = State.idle {
        didSet {
            if case .problem(let message) = state, state != oldValue { AppLog.sync.error("\(message, privacy: .public)") }
        }
    }
    private(set) var snapshot = CloudSnapshot()
    private(set) var lastSynced: Date?
    /// A short note about what the last sync did, such as loading another device's changes.
    private(set) var notice: String? {
        didSet { if let notice { AppLog.sync.info("\(notice, privacy: .public)") } }
    }
    @ObservationIgnored private var running = false

    var isSyncing: Bool {
        if case .working = state { true } else { false }
    }

    var symbol: String {
        switch state {
        case .idle: "icloud"
        case .working: "arrow.triangle.2.circlepath.icloud"
        case .upToDate: "checkmark.icloud"
        case .notTracked: "icloud.slash"
        case .problem: "exclamationmark.icloud"
        }
    }

    var summary: String {
        switch state {
        case .idle:
            return "Not checked yet."
        case .working(let message):
            return message
        case .upToDate:
            var text = "Up to date."
            if snapshot.cloudOnly > 0 {
                text += " \(snapshot.cloudOnly) file\(snapshot.cloudOnly == 1 ? " is" : "s are") in the cloud only and download when opened."
            }
            if snapshot.hasConflicts { text += " iCloud kept conflicting versions of a file; reload and check your latest changes." }
            return text
        case .notTracked:
            return "Sync status isn’t available for this location. Sync Now still loads the latest catalog from disk."
        case .problem(let message):
            return message
        }
    }

    /// Fetches the newest catalog from the cloud, loads it if another device changed it, then
    /// reports upload and download progress until the folder settles.
    ///
    /// - Parameters:
    ///   - canReload: False while something is changing the library, such as an import.
    ///   - force: Automatic syncs pass false and are skipped if one just ran.
    func sync(library: LibraryManager, canReload: Bool = true, force: Bool = true) async {
        // The sync that runs when the app opens may start before the catalog has been read.
        await library.waitUntilLoaded()
        guard library.isAvailable, !running else { return }
        if !force, let lastSynced, Date().timeIntervalSince(lastSynced) < 20 { return }
        running = true
        defer { running = false }
        notice = nil
        state = .working("Checking for changes…")
        let root = library.directory
        let catalog = root.appendingPathComponent("catalog.json")

        // Asking for the catalog makes the provider fetch its newest version; wait for it.
        do { try await CloudFile.ensureLocal(catalog) }
        catch {
            state = .problem("Could not reach the library catalog: \(error.localizedDescription)")
            return
        }
        for _ in 0..<15 where await Self.isDownloading(catalog) {
            try? await Task.sleep(for: .seconds(1))
        }
        await loadChanges(library: library, catalog: catalog, canReload: canReload)

        // Report progress until uploads and downloads finish, but don't poll forever.
        for attempt in 0..<60 {
            snapshot = await Task.detached { CloudFile.inspect(root: root) }.value
            if let error = snapshot.error {
                state = .problem("iCloud reported a problem: \(error)")
                return
            }
            guard snapshot.isCloud else {
                state = .notTracked
                lastSynced = Date()
                return
            }
            if snapshot.uploading == 0 && snapshot.downloading == 0 { break }
            if snapshot.uploading > 0 {
                state = .working("Uploading \(snapshot.uploading) item\(snapshot.uploading == 1 ? "" : "s") to iCloud…")
            } else {
                state = .working("Downloading \(snapshot.downloading) item\(snapshot.downloading == 1 ? "" : "s") from iCloud…")
            }
            if attempt == 59 { break }
            try? await Task.sleep(for: .seconds(3))
            await loadChanges(library: library, catalog: catalog, canReload: canReload)
        }
        state = .upToDate
        lastSynced = Date()
    }

    private func loadChanges(library: LibraryManager, catalog: URL, canReload: Bool) async {
        guard canReload,
              let data = try? await Task.detached(operation: { try CloudFile.coordinatedData(at: catalog) }).value,
              library.catalogDiffers(from: data) else { return }
        await library.reloadInBackground()
        notice = "Loaded changes made on another device."
    }

    private static func isDownloading(_ url: URL) async -> Bool {
        await Task.detached {
            (try? url.resourceValues(forKeys: [.ubiquitousItemIsDownloadingKey]))?.ubiquitousItemIsDownloading == true
        }.value
    }
}
