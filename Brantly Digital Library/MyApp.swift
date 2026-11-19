import SwiftUI

@main
struct BrantlyDigitalLibraryApp: App {
    @State private var libraryManager = LibraryManager(loadsInBackground: true)
    @State private var readers = ReaderWorkspace()
    @State private var fileImporter = FileImporter()
    @State private var watchedFolder = WatchedFolderManager()
    @State private var syncMonitor = LibrarySyncMonitor()
    #if os(macOS)
    @State private var writingApplication = WritingApplicationTracker()
    @State private var wordIntegration = WordIntegrationServer()
    @State private var wordSetup = WordAddInSetup()
    #endif
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        platformScenes
            .onChange(of: scenePhase) { _, phase in
                // Record edits are saved in groups; write any that are waiting before the app
                // is hidden, suspended, or closed.
                if phase != .active { libraryManager.flushPendingSave() }
            }
    }

    @SceneBuilder
    private var platformScenes: some Scene {
        #if os(macOS)
        macOSScenes
        #else
        iPadScenes
        #endif
    }

    #if os(macOS)
    @SceneBuilder
    private var macOSScenes: some Scene {
        Window("Brantly Library", id: "library") {
            LibraryWorkspaceView()
                .environment(readers)
                .environment(libraryManager)
                .environment(fileImporter)
                .environment(watchedFolder)
                .environment(syncMonitor)
                .environment(writingApplication)
                .modifier(AppTextColorModifier())
                .frame(minWidth: 900, minHeight: 600)
                .task { wordIntegration.start(library: libraryManager) }
                .modifier(WordAddInSetupPrompt(setup: wordSetup))
        }
        .commands {
            CiteCommands()
            WordAddInCommands()
            AcknowledgementsCommands()
        }

        // Floats above other apps so citations can be copied while writing.
        Window("Quick Cite", id: QuickCiteView.windowID) {
            QuickCiteView()
                .environment(libraryManager)
                .environment(writingApplication)
                .modifier(AppTextColorModifier())
        }
        .windowLevel(.floating)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 380, height: 460)

        Window("Research Browser", id: ResearchBrowserView.windowID) {
            ResearchBrowserView()
                .environment(libraryManager)
                .environment(fileImporter)
                .modifier(AppTextColorModifier())
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1080, height: 760)

        WindowGroup("Edit Metadata", for: UUID.self) { $bookID in
            MetadataEditorWindow(bookID: bookID)
                .environment(libraryManager)
                .modifier(AppTextColorModifier())
        }
        .windowLevel(.floating)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 700, height: 760)

        Window("Set Up Word Add-in", id: WordAddInSetup.windowID) {
            WordAddInSetupView()
                .environment(wordSetup)
                .environment(wordIntegration)
        }
        .windowResizability(.contentSize)

        Window("Acknowledgements", id: AcknowledgementsView.windowID) {
            AcknowledgementsView()
        }
        .defaultSize(width: 680, height: 620)

        Settings {
            AppAppearanceSettingsView()
        }
    }
    #else
    /// iPadOS has no Settings scene, Help menu, Quick Cite, or Word add-in; settings and
    /// acknowledgements open from the library toolbar instead.
    @SceneBuilder
    private var iPadScenes: some Scene {
        WindowGroup {
            LibraryWorkspaceView()
                .environment(readers)
                .environment(libraryManager)
                .environment(fileImporter)
                .environment(watchedFolder)
                .environment(syncMonitor)
                .modifier(AppTextColorModifier())
        }

        WindowGroup("Research Browser", id: ResearchBrowserView.windowID) {
            ResearchBrowserView()
                .environment(libraryManager)
                .environment(fileImporter)
                .modifier(AppTextColorModifier())
        }

        WindowGroup("Edit Metadata", for: UUID.self) { $bookID in
            MetadataEditorWindow(bookID: bookID)
                .environment(libraryManager)
                .modifier(AppTextColorModifier())
        }
    }
    #endif
}

private struct MetadataEditorWindow: View {
    @Environment(LibraryManager.self) private var library
    let bookID: UUID?

    var body: some View {
        if let bookID, let book = library.books.first(where: { $0.id == bookID }) {
            EditMetadataView(book: book)
        } else {
            ContentUnavailableView("Item Unavailable", systemImage: "books.vertical")
                .frame(minWidth: 420, minHeight: 300)
        }
    }
}
