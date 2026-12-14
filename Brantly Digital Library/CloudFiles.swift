import Foundation

/// Shares provider materialization work so covers, prefetching, and readers never start the
/// same cloud download independently.
private actor CloudTransferCoordinator {
    static let shared = CloudTransferCoordinator()
    private var transfers: [URL: Task<Void, Error>] = [:]

    func ensureLocal(_ url: URL) async throws {
        let key = url.standardizedFileURL
        if let transfer = transfers[key] {
            try await transfer.value
            return
        }
        let transfer = Task.detached(priority: .userInitiated) {
            try CloudFile.materialize(key)
        }
        transfers[key] = transfer
        defer { transfers[key] = nil }
        try await transfer.value
    }
}

/// Access to library files that may live in a cloud provider (iCloud Drive, Nextcloud, …)
/// and exist on this device only as placeholders until they are opened.
enum CloudFile {
    /// Makes sure the file's contents are on this device, downloading just this file if needed.
    ///
    /// A coordinated read asks the file provider to materialize the item and returns once it is
    /// present, so this suspends for as long as the download takes. Coordinating always runs,
    /// not just for iCloud items, so other file providers (such as Nextcloud) are covered too.
    nonisolated static func ensureLocal(_ url: URL) async throws {
        try await CloudTransferCoordinator.shared.ensureLocal(url)
    }

    fileprivate nonisolated static func materialize(_ url: URL) throws {
        // Starting the download first lets iCloud report progress and prioritize this file.
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        var coordinationError: NSError?
        var readError: Error?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
            // Nothing to read; coordinating is what waits for the download.
            if !FileManager.default.fileExists(atPath: coordinatedURL.path) { readError = CocoaError(.fileNoSuchFile) }
        }
        if let error = coordinationError ?? readError { throw error }
    }

    /// False only for an iCloud item that has not been fully downloaded.
    nonisolated static func isLocal(_ url: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        guard let values = try? url.resourceValues(forKeys: keys), values.isUbiquitousItem == true else { return true }
        return values.ubiquitousItemDownloadingStatus == .current
    }

    /// Reads a small file, waiting for the provider to download it first. Use for the catalog,
    /// which must be loaded before anything can be shown.
    nonisolated static func coordinatedData(at url: URL) throws -> Data {
        var coordinationError: NSError?
        var result: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
            result = Result { try Data(contentsOf: coordinatedURL) }
        }
        if let coordinationError { throw coordinationError }
        return try result?.get() ?? Data()
    }

    /// Requests a background download without waiting, for optional files such as covers.
    nonisolated static func requestDownload(_ url: URL) {
        if !isLocal(url) { try? FileManager.default.startDownloadingUbiquitousItem(at: url) }
    }

    /// Materializes an optional file without making its failure user-visible.
    nonisolated static func prefetch(_ url: URL) {
        Task(priority: .utility) { try? await ensureLocal(url) }
    }
}
