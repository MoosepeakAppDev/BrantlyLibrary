import SwiftUI

@main
struct BrantlyDigitalLibraryApp: App {
    @NSApplicationDelegateAdaptor(LibraryAppDelegate.self) private var appDelegate
    @State private var libraryManager = LibraryManager()
    @State private var readers = ReaderWorkspace()
    @State private var fileImporter = FileImporter()

    var body: some Scene {
        Window("Brantly Library", id: "library") {
            LibraryWorkspaceView()
                .environment(readers)
                .environment(libraryManager)
                .environment(fileImporter)
                .frame(minWidth: 900, minHeight: 600)
        }
    }
}

@MainActor
final class LibraryAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Set the running Dock icon explicitly, including Xcode development launches.
        guard let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
              let icon = NSImage(contentsOf: url) else { return }
        NSApplication.shared.applicationIconImage = icon
    }
}
