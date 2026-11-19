import Foundation
import OSLog

/// Messages for Console.app, by area of the app. Problems shown in the app are logged here too,
/// so they can still be investigated after the message has been dismissed.
enum AppLog {
    private nonisolated static let subsystem = Bundle.main.bundleIdentifier ?? "Brantly Digital Library"
    /// Loading and saving the catalog, covers, and History.
    nonisolated static let storage = Logger(subsystem: subsystem, category: "storage")
    /// Bringing in changes from other devices and reporting iCloud status.
    nonisolated static let sync = Logger(subsystem: subsystem, category: "sync")
}
