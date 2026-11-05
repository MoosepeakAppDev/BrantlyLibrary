import SwiftUI

@main
struct BrantlyDigitalLibraryApp: App {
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
