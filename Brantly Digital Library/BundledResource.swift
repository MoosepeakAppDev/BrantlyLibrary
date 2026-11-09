import Foundation

enum BundledResource {
    /// Locates a bundled Brantly Cite file, whether resources are copied flat or in a folder.
    nonisolated static func url(named name: String) -> URL? {
        let base = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        return [base, base.appendingPathComponent("BrantlyCite")]
            .map { $0.appendingPathComponent(name) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
