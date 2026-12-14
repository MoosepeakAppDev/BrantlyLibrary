import SwiftUI

struct LibraryView: View {
    @Environment(LibraryManager.self) private var library
    @Environment(FileImporter.self) private var importer
    @Environment(ReaderWorkspace.self) private var readers
    @Environment(WatchedFolderManager.self) private var watchedFolder
    @Environment(\.openWindow) private var openWindow
    private var browser: LibraryBrowserState { readers.browser }
    @State private var showStorage = false
    @Environment(LibrarySyncMonitor.self) private var syncMonitor
    #if os(iOS)
    @State private var showAppSettings = false
    #endif
    @State private var showResearch = false
    @State private var showImportReferences = false
    @State private var showAddByIdentifier = false
    @State private var showWatchedFolder = false
    @State private var showCreateCollection = false
    @State private var showingAcademicSearch = false
    @State private var inlineEditingBookID: UUID?
    @State private var conflictBook: Book?
    @State private var sidebarSelection = LibrarySidebarSelection.all
    @State private var statusBook: Book?
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    /// Sends a DOI or arXiv ID found in an imported PDF to Crossref or arXiv to fill its details.
    @AppStorage(FileImporter.lookUpKey) private var lookUpOnImport = true
    /// File modification dates for the Date Modified sort and column.
    @State private var modifiedDates: [UUID: Date] = [:]

    /// The last shelf contents, reused while the books and filter are unchanged.
    @State private var shelfCache = BookListCache()

    private var filteredBooks: [Book] {
        let filter = BookFilter(
            category: browser.category, format: browser.format, referenceKind: browser.referenceKind,
            flag: browser.flag, flaggedOnly: sidebarSelection == .flagged, conflictsOnly: sidebarSelection == .conflicts,
            tag: browser.tag, genre: sidebarSelection.genre, recentlyReadOnly: sidebarSelection == .recentlyRead,
            missingDetailsOnly: sidebarSelection == .missingDetails,
            projectName: sidebarSelection.projectName, query: browser.query, sort: browser.sort, ascending: browser.ascending
        )
        return shelfCache.books(library.books, filter: filter, modified: modifiedDates)
    }

    /// Changes whenever modification dates could be out of date: books added or removed,
    /// a reader opened or closed, or a view that shows them selected.
    private var modifiedDatesKey: String {
        "\(library.books.count)|\(readers.dockedBook?.id.uuidString ?? "")|\(browser.sort == .dateModified || !browser.grid)"
    }

    var body: some View {
        @Bindable var browser = browser
        @Bindable var importer = importer
        @Bindable var library = library
        NavigationSplitView(columnVisibility: $columnVisibility) {
            LibrarySidebar(
                books: library.books,
                projectNames: library.projectNames,
                selection: $sidebarSelection,
                importProgress: importer.importProgress,
                isImporting: importer.isImporting,
                openAcademicSearch: { showingAcademicSearch = true },
                openResearchWorkspace: { showResearch = true },
                createCollection: { showCreateCollection = true },
                showStorage: { showStorage = true },
                importFiles: { importer.isPresented = true }
            )
            .onChange(of: sidebarSelection) { _, selection in
                applySidebarSelection(selection)
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 270, max: 330)
        } content: {
            LibraryContentColumn(
                showingAcademicSearch: showingAcademicSearch,
                books: filteredBooks,
                allBooks: library.books,
                importer: importer,
                browser: browser,
                modifiedDates: $modifiedDates,
                modifiedDatesKey: modifiedDatesKey
            )
            .toolbar {
                Button {
                    Task { await syncMonitor.sync(library: library, canReload: !importer.isImporting) }
                } label: { Label("Sync", systemImage: syncMonitor.symbol) }
                    .disabled(syncMonitor.isSyncing)
                    .help("Sync: \(syncMonitor.summary)")
                Button { showStorage = true } label: { Label("Library storage", systemImage: "externaldrive") }
                #if os(iOS)
                Button { showAppSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                #endif
                Button { openWindow(id: ResearchBrowserView.windowID) } label: { Label("Research browser", systemImage: "globe") }
                    .help("Search Google Scholar or your library and import PDF links")
                #if os(macOS)
                Button { openWindow(id: QuickCiteView.windowID) } label: { Label("Quick Cite", systemImage: "quote.bubble") }
                    .help("Open Quick Cite (⌃⌘C) to copy citations while writing")
                #endif
                Menu {
                    Button("Import Books and PDFs…", systemImage: "doc.badge.plus") { importer.isPresented = true }
                    Button("Import and Clean Up Books…", systemImage: "wand.and.stars") {
                        browser.cleanupRequest = BookCleanupRequest(mode: .importing)
                    }
                    Button("Add by Identifier (DOI, ISBN, PMID, arXiv)…", systemImage: "number") { showAddByIdentifier = true }
                    Button("Import References (RIS, BibTeX)…", systemImage: "square.and.arrow.down") { showImportReferences = true }
                    Button("Watched Folder…", systemImage: "folder.badge.gearshape") { showWatchedFolder = true }
                    Divider()
                    Button("Clean Up All Book Metadata…", systemImage: "books.vertical") {
                        browser.cleanUp(Set(library.books.map(\.id)), in: library.books)
                    }
                    .disabled(!library.books.contains { $0.research.kind == .book })
                    Divider()
                    Toggle("Automatically Find Metadata for New Imports", isOn: $lookUpOnImport)
                } label: {
                    Label("Add to library", systemImage: "plus")
                } primaryAction: {
                    importer.isPresented = true
                }
                .disabled(importer.isImporting)
                .help("Import books and PDFs. Hold for more ways to add references.")
            }
        } detail: {
            LibraryDetailColumn(
                showingAcademicSearch: $showingAcademicSearch,
                inlineEditingBookID: $inlineEditingBookID,
                conflictBook: $conflictBook,
                statusBook: $statusBook,
                showCreateCollection: $showCreateCollection
            )
        }
        #if os(iOS)
        // The default iPad style slides the sidebar over the book list; balanced shifts the
        // other columns aside so nothing is covered.
        .navigationSplitViewStyle(.balanced)
        #endif
        .inspector(isPresented: $showResearch) {
            ResearchWorkspaceView(close: { showResearch = false })
                .inspectorColumnWidth(min: 620, ideal: 760, max: 1000)
        }
        .sheet(isPresented: $showStorage) { LibraryStorageView() }
        #if os(iOS)
        .sheet(isPresented: $showAppSettings) { IPadSettingsView() }
        #endif
        .sheet(item: $browser.cleanupRequest) { BookCleanupView(request: $0) }
        .sheet(isPresented: Binding(get: { browser.findingDetailsIDs != nil }, set: { if !$0 { browser.findingDetailsIDs = nil } })) {
            RetrieveMetadataView(books: library.books.filter { browser.findingDetailsIDs?.contains($0.id) == true }, findsTitleAndAuthor: true)
        }
        .confirmationDialog(
            "Remove \(browser.removingIDs?.count ?? 0) items from your library?",
            isPresented: Binding(get: { browser.removingIDs != nil }, set: { if !$0 { browser.removingIDs = nil } })
        ) {
            Button("Remove \(browser.removingIDs?.count ?? 0) Items", role: .destructive) {
                if let ids = browser.removingIDs {
                    if ids.contains(where: { $0 == readers.dockedBook?.id }) { readers.closeAll() }
                    library.removeBooks(ids)
                    browser.selectedIDs.subtract(ids)
                }
                browser.removingIDs = nil
            }
        } message: {
            Text("Their records are removed from the catalog. The original files and managed copies are kept.")
        }
        .sheet(isPresented: $showImportReferences) { ImportReferencesView() }
        .sheet(isPresented: $showAddByIdentifier) { AddByIdentifierView() }
        .sheet(isPresented: $showWatchedFolder) { WatchedFolderView() }
        .sheet(isPresented: $showCreateCollection) {
            NewLibraryCollectionView(selectedBookID: browser.selectedID)
        }
        .sheet(isPresented: $importer.isReviewPresented) { ImportReviewView() }
        .sheet(item: $conflictBook) { conflict in
            if let originalID = conflict.conflictOf,
               let original = library.books.first(where: { $0.id == originalID }) {
                // Either record's cover may be chosen, so both are read into memory here.
                ConflictResolutionView(original: library.withLoadedCover(original), conflict: library.withLoadedCover(conflict))
            } else {
                ContentUnavailableView("Original Record Unavailable", systemImage: "exclamationmark.triangle")
            }
        }
        .sheet(item: $statusBook) { ArticleStatusView(book: $0) }
        .task { await watchedFolder.run(importer: importer, library: library) }
        .onChange(of: browser.selectedID) { _, selectedID in
            prefetchDocuments(around: selectedID)
        }
        .tint(.teal)
        .fileImporter(isPresented: $importer.isPresented, allowedContentTypes: FileImporter.contentTypes, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await importer.importBooks(from: urls, into: library) }
            case .failure(let error): library.errorMessage = error.localizedDescription
            }
        }
        .alert("Library issue", isPresented: Binding(get: { library.errorMessage != nil }, set: { if !$0 { library.errorMessage = nil } })) {
            Button("OK") { library.errorMessage = nil }
        } message: { Text(library.errorMessage ?? "") }
        .confirmationDialog("Remove this book from your library?", isPresented: Binding(get: { browser.removing != nil }, set: { if !$0 { browser.removing = nil } })) {
            Button("Remove from library", role: .destructive) {
                if let book = browser.removing { library.removeBook(book) }
                browser.removing = nil
            }
        } message: { Text("The original file and managed copy will be kept.") }
    }

    private func applySidebarSelection(_ selection: LibrarySidebarSelection) {
        browser.category = selection.category
        browser.format = selection.format
        browser.referenceKind = selection.referenceKind
        browser.flag = selection.flag
        browser.tag = selection.tagName ?? ""
        browser.query = ""

    }

    /// Starts a low-priority cloud fetch before the reader is opened. iPadOS limits this to the
    /// selected item to protect cellular data and storage; macOS also warms its immediate neighbors.
    private func prefetchDocuments(around selectedID: UUID?) {
        let books = filteredBooks
        guard let selectedID, let selectedIndex = books.firstIndex(where: { $0.id == selectedID }) else { return }
        #if os(iOS)
        let indices = selectedIndex...selectedIndex
        #else
        let indices = max(books.startIndex, selectedIndex - 1)...min(books.index(before: books.endIndex), selectedIndex + 1)
        #endif
        for index in indices {
            let book = books[index]
            guard book.hasFile else { continue }
            CloudFile.prefetch(URL(fileURLWithPath: book.filePath))
        }
    }
}

/// The details column: one book's details, actions for several selected books, or a docked
/// reader. Selecting books changes only what this view reads, so the sidebar and the shelf are
/// not redrawn for every tap.
private struct LibraryDetailColumn: View {
    @Environment(LibraryManager.self) private var library
    @Environment(ReaderWorkspace.self) private var readers
    private var browser: LibraryBrowserState { readers.browser }
    @Binding var showingAcademicSearch: Bool
    @Binding var inlineEditingBookID: UUID?
    @Binding var conflictBook: Book?
    @Binding var statusBook: Book?
    @Binding var showCreateCollection: Bool
    /// The reference-only record a file is being attached to.
    @State private var attaching: Book?

    var body: some View {
        if showingAcademicSearch {
            EmbeddedAcademicSearchView(close: { showingAcademicSearch = false })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationSplitViewColumnWidth(min: 600, ideal: 1100)
        } else if readers.dockedBook != nil && readers.placement == .side {
            DockedReaderPanel()
                .frame(minWidth: 330)
                .navigationSplitViewColumnWidth(min: 330, ideal: 600)
        } else if browser.selectedIDs.count > 1 {
            MultipleSelectionPanel(books: library.books.filter { browser.selectedIDs.contains($0.id) }, browser: browser)
                .navigationTitle("\(browser.selectedIDs.count) selected")
        } else if let book = library.books.first(where: { $0.id == browser.selectedID }) {
            TabView {
                HorizontalSplit {
                    if browser.showPreview, book.hasFile, [.pdf, .epub, .kepub].contains(book.format) {
                        DetailDocumentPreview(book: book)
                            .frame(minWidth: 300, idealWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if inlineEditingBookID == book.id {
                        EditMetadataView(
                            book: book,
                            compact: true,
                            close: { inlineEditingBookID = nil }
                        )
                        .frame(minWidth: 360, idealWidth: 430, maxWidth: 520, maxHeight: .infinity)
                    } else {
                    ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                    BookSummaryPanel(
                        book: book,
                        open: {
                            var opened = book
                            opened.lastOpenDate = Date()
                            library.updateBook(opened)
                            readers.dock(opened)
                        },
                        attach: { attaching = book }
                    )
                    .fileImporter(isPresented: Binding(get: { attaching != nil }, set: { if !$0 { attaching = nil } }),
                                  allowedContentTypes: FileImporter.contentTypes) { result in
                        guard let target = attaching else { return }
                        attaching = nil
                        if case .success(let url) = result { attach(url, to: target.id) }
                    }
                    GroupBox("Metadata") {
                        VStack(alignment: .leading, spacing: 10) {
                            LabeledContent("Title", value: book.title)
                            LabeledContent("Authors", value: book.author)
                            LabeledContent("Type", value: book.research.kind.rawValue)
                            LabeledContent("Category", value: book.category.rawValue)
                            if let genre = book.genre { LabeledContent("Genre", value: genre.rawValue) }
                            LabeledContent("Format", value: book.kindLabel)
                    if let published = book.publicationDateText {
                        LabeledContent("Published", value: published)
                    } else if let date = book.publicationDate {
                        LabeledContent("Published", value: date.formatted(date: .abbreviated, time: .omitted))
                    }
                    if let publisher = book.publisher { LabeledContent("Publisher", value: publisher) }
                    if let place = book.publicationPlace { LabeledContent("Publication place", value: place) }
                            if let year = book.copyrightYear { LabeledContent("Copyright year", value: year) }
                            if let series = book.series, !series.isEmpty { LabeledContent("Series", value: series) }
                            if let index = book.seriesIndex { LabeledContent("Series number", value: String(index)) }
                            if let isbn = book.isbn, !isbn.isEmpty { LabeledContent("ISBN", value: isbn) }
                            if !book.research.doi.isEmpty { LabeledContent("DOI", value: book.research.doi) }
                            OpenAlexCitationMetricView(book: book)
                            if !book.research.pmid.isEmpty { LabeledContent("PMID", value: book.research.pmid) }
                            if !book.research.arxivID.isEmpty { LabeledContent("arXiv", value: book.research.arxivID) }
                            if !book.research.issn.isEmpty { LabeledContent("ISSN", value: book.research.issn) }
                            if !book.research.container.isEmpty { LabeledContent("Publication", value: book.research.container) }
                            if !book.research.volume.isEmpty { LabeledContent("Volume", value: book.research.volume) }
                            if !book.research.issue.isEmpty { LabeledContent("Issue", value: book.research.issue) }
                            if !book.research.pages.isEmpty { LabeledContent("Pages", value: book.research.pages) }
                            if !book.research.edition.isEmpty { LabeledContent("Edition", value: book.research.edition) }
                            if !book.research.editors.isEmpty { LabeledContent("Editors", value: book.research.editors) }
                            if !book.research.accessed.isEmpty { LabeledContent("Accessed", value: book.research.accessed) }
                            if !book.research.citationKey.isEmpty { LabeledContent("Citation key", value: book.research.citationKey) }
                            if !book.research.url.isEmpty { LabeledContent("URL", value: book.research.url) }
                            if !book.research.institution.isEmpty { LabeledContent("Institution", value: book.research.institution) }
                            if !book.research.thesisType.isEmpty { LabeledContent("Thesis type", value: book.research.thesisType) }
                            if !book.research.reportNumber.isEmpty { LabeledContent("Report number", value: book.research.reportNumber) }
                            if !book.research.question.isEmpty { LabeledContent("Research question", value: book.research.question) }
                            if !book.research.framework.isEmpty { LabeledContent("Framework", value: book.research.framework) }
                            if !book.research.methods.isEmpty { LabeledContent("Methods", value: book.research.methods) }
                            if !book.research.population.isEmpty { LabeledContent("Population", value: book.research.population) }
                            if !book.research.findings.isEmpty { LabeledContent("Findings", value: book.research.findings) }
                            if !book.research.limitations.isEmpty { LabeledContent("Limitations", value: book.research.limitations) }
                            if !book.research.interpretation.isEmpty { LabeledContent("Interpretation", value: book.research.interpretation) }
                            if !book.research.evidencePage.isEmpty { LabeledContent("Evidence page", value: book.research.evidencePage) }
                            if !book.research.notes.isEmpty { LabeledContent("Research notes", value: book.research.notes) }
                            if !book.research.statusChecked.isEmpty { LabeledContent("Status checked", value: book.research.statusChecked) }
                            if !book.research.metadataSource.isEmpty { LabeledContent("Metadata source", value: book.research.metadataSource) }
                            if !book.research.projects.isEmpty {
                                LabeledContent("Collections", value: book.research.projects.keys.sorted().formatted())
                            }
                        }
                        .padding(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack {
                        Menu("Copy citation") {
                            ForEach(CitationStyle.allCases) { style in
                                Button(style.rawValue) { CitationFormatter.copy([book], style: style) }
                            }
                        }
                        .fixedSize()
                        Button("Export citation (RIS)…") {
                            RISExporter.export(book) { library.errorMessage = $0 }
                        }
                    }
                    Button("Edit metadata", systemImage: "slider.horizontal.3") {
                        inlineEditingBookID = book.id
                    }
                    if book.conflictOf != nil {
                        Button("Resolve Simultaneous Edit…", systemImage: "arrow.triangle.merge") {
                            conflictBook = book
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Menu("Collections", systemImage: "folder") {
                        if library.projectNames.isEmpty {
                            Button("Create Collection…") { showCreateCollection = true }
                        } else {
                            ForEach(library.projectNames, id: \.self) { collection in
                                Toggle(collection, isOn: Binding(
                                    get: { book.research.projects[collection] != nil },
                                    set: { isIncluded in
                                        var updated = book
                                        if isIncluded {
                                            updated.research.projects[collection] = .inbox
                                        } else {
                                            updated.research.projects.removeValue(forKey: collection)
                                        }
                                        library.updateBook(updated)
                                    }
                                ))
                            }
                            Divider()
                            Button("New Collection…") { showCreateCollection = true }
                        }
                    }
                    Button("Check Retraction & Open Access…", systemImage: "checkmark.shield") { statusBook = book }
                        .disabled(CrossrefService.normalizedDOI(book.research.doi) == nil)
                    if !book.research.retractionNotice.isEmpty {
                        Label(book.research.retractionNotice, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                    if let url = URL(string: book.research.openAccessPDF), !book.research.openAccessPDF.isEmpty {
                        Link("Open access PDF", destination: url)
                    }
                    Button("Remove from library", role: .destructive) { browser.removing = book }
                }
                .padding(24)
                    }
                    .frame(minWidth: 330, idealWidth: 430)
                    }
                }
                .tabItem { Label("Details", systemImage: "info.circle") }

                RelatedWorkView(book: book)
                    .tabItem { Label("Related Work", systemImage: "point.3.connected.trianglepath.dotted") }

                WorkNotesView(book: book)
                    .tabItem { Label("Notes", systemImage: "note.text") }
            }
            .padding(.top, 12)
            .navigationTitle("Book details")
        } else {
            VStack(spacing: 12) {
                Image("LibraryWelcome")
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Brantly bookshelf")
                Text("Select a book").font(.title2)
                Text("Its story starts here.").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func attach(_ url: URL, to id: UUID) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do { try library.attachFile(url, to: id) }
        catch { library.errorMessage = "Could not attach the file: \(error.localizedDescription)" }
    }
}

private struct EmbeddedAcademicSearchView: View {
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label("Academic Search", systemImage: "magnifyingglass")
                    .font(.headline)
                Spacer()
                Button("Back to Library", systemImage: "books.vertical", action: close)
                    .buttonStyle(.bordered)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
            ResearchBrowserView()
        }
    }
}

private struct LibraryContentColumn: View {
    let showingAcademicSearch: Bool
    let books: [Book]
    let allBooks: [Book]
    let importer: FileImporter
    let browser: LibraryBrowserState
    @Binding var modifiedDates: [UUID: Date]
    let modifiedDatesKey: String

    var body: some View {
        if showingAcademicSearch {
            Color.clear
                .navigationSplitViewColumnWidth(min: 0, ideal: 0, max: 0)
                .accessibilityHidden(true)
        } else {
            LibraryCenterContent(
                books: books,
                allBooks: allBooks,
                importer: importer,
                browser: browser,
                modifiedDates: $modifiedDates,
                modifiedDatesKey: modifiedDatesKey
            )
        }
    }
}

private struct LibraryCenterContent: View {
    @Environment(WatchedFolderManager.self) private var watcher
    let books: [Book]
    let allBooks: [Book]
    let importer: FileImporter
    let browser: LibraryBrowserState
    @Binding var modifiedDates: [UUID: Date]
    let modifiedDatesKey: String

    var body: some View {
        @Bindable var browser = browser
        @Bindable var importer = importer
        BookshelfContent(
                books: books,
                libraryIsEmpty: allBooks.isEmpty,
                isImporting: importer.isImporting,
                importProgress: importer.importProgress,
                sort: $browser.sort,
                ascending: $browser.ascending,
                modifiedDates: modifiedDates,
                grid: $browser.grid,
                selection: $browser.selectedIDs,
                importBooks: { importer.isPresented = true },
                removeBooks: { browser.removingIDs = $0 },
                cleanUpBooks: { browser.cleanUp($0, in: allBooks) },
                findDetails: { browser.findingDetailsIDs = $0 }
            )
            .safeAreaInset(edge: .top, spacing: 0) {
                WatchedFolderPendingBar {
                    browser.cleanupRequest = BookCleanupRequest(
                        mode: .importing, files: watcher.pendingFiles,
                        onFinish: { watcher.markHandled($0) }
                    )
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                LibraryStatusBar(
                    selectedCount: browser.selectedIDs.count,
                    total: books.count,
                    canPreview: browser.selectedID
                        .flatMap { id in books.first { $0.id == id } }
                        .map { $0.hasFile && [.pdf, .epub, .kepub].contains($0.format) } ?? false,
                    showPreview: $browser.showPreview
                )
            }
            #if os(macOS)
            .frame(minWidth: 350)
            #endif
            // iPadOS can make this column narrower than its minimum; a fixed minimum width then
            // pushes the shelf past both edges of the column, clipping text at the screen edge.
            .navigationSplitViewColumnWidth(min: 350, ideal: 560, max: 1000)
            .searchable(text: $browser.query, prompt: "Title, author, publication, series, or tag")
            .task(id: modifiedDatesKey) {
                guard browser.sort == .dateModified || !browser.grid else { return }
                // One file-system query per book; read them off the main thread.
                let books = allBooks
                let dates = await Task.detached(priority: .userInitiated) { BookSorter.modificationDates(for: books) }.value
                guard !Task.isCancelled else { return }
                modifiedDates = dates
            }
    }
}

/// The strip under the book list: how many books are selected, and the preview toggle.
private struct LibraryStatusBar: View {
    let selectedCount: Int
    let total: Int
    let canPreview: Bool
    @Binding var showPreview: Bool

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Text("\(selectedCount) of \(total) selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    showPreview.toggle()
                } label: {
                    Label(showPreview ? "Hide preview" : "Open preview", systemImage: showPreview ? "eye.fill" : "eye")
                        .labelStyle(.iconOnly)
                        .touchTarget()
                }
                .buttonStyle(.plain)
                .foregroundStyle(canPreview ? Color.accentColor : Color.secondary)
                .disabled(!canPreview)
                .help(showPreview ? "Hide the file preview" : "Open the file preview")
            }
            .padding(.horizontal, paneEdgeInset)
            .padding(.vertical, 4)
        }
        .background(.bar)
    }
}

private enum LibrarySidebarSelection: Hashable {
    case search
    case all
    case recentlyRead
    case flagged
    case conflicts
    case missingDetails
    case tag(String)
    case project(String)
    case category(BookCategory)
    case genre(FictionGenre)
    case referenceKind(ReferenceKind)
    case format(BookFormat)
    case flag(BookFlag)

    var tagName: String? {
        guard case let .tag(name) = self else { return nil }
        return name
    }

    var projectName: String? {
        guard case let .project(name) = self else { return nil }
        return name
    }

    var category: BookCategory? {
        if case .genre = self { return .fiction }
        guard case let .category(value) = self else { return nil }
        return value
    }

    var genre: FictionGenre? {
        guard case let .genre(value) = self else { return nil }
        return value
    }

    var referenceKind: ReferenceKind? {
        guard case let .referenceKind(value) = self else { return nil }
        return value
    }

    var format: BookFormat? {
        guard case let .format(value) = self else { return nil }
        return value
    }

    var flag: BookFlag? {
        guard case let .flag(value) = self else { return nil }
        return value
    }
}

/// The tags and counts the sidebar shows, gathered in one pass over the records. A large
/// library can hold tens of thousands of distinct tags, such as subject headings from imported
/// EPUBs, so the sidebar lists only some of them at a time.
nonisolated struct LibrarySidebarSummary {
    /// How many tags the sidebar lists at once.
    static let shownTagLimit = 30

    /// Every distinct tag, most used first, with its search text.
    private let tagsByUse: [(tag: String, folded: String)]
    let conflictCount: Int
    /// Records with a placeholder title or an unknown author.
    let missingDetailsCount: Int
    /// How many records belong to each collection.
    let projectCounts: [String: Int]

    var tagCount: Int { tagsByUse.count }

    init(_ books: [Book]) {
        var tagUses: [String: Int] = [:]
        var projects: [String: Int] = [:]
        var conflicts = 0
        var missingDetails = 0
        for book in books {
            for tag in Set(book.tags) { tagUses[tag, default: 0] += 1 }
            for project in book.research.projects.keys { projects[project, default: 0] += 1 }
            if book.conflictOf != nil { conflicts += 1 }
            if MetadataRetrieval.needsTitleOrAuthor(book) { missingDetails += 1 }
        }
        // Plain comparison breaks ties; a localized one is too slow for this many tags.
        tagsByUse = tagUses
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map { ($0.key, BookSearchText.fold($0.key)) }
        conflictCount = conflicts
        missingDetailsCount = missingDetails
        projectCounts = projects
    }

    /// The most used tags, or with a query, the most used tags that contain it, in
    /// alphabetical order.
    func tags(matching query: String) -> [String] {
        let needle = BookSearchText.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let matches: [String] = needle.isEmpty
            ? tagsByUse.prefix(Self.shownTagLimit).map(\.tag)
            : Array(tagsByUse.lazy.filter { $0.folded.contains(needle) }.prefix(Self.shownTagLimit).map(\.tag))
        return matches.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

private struct LibrarySidebar: View {
    @Environment(LibraryManager.self) private var library
    let books: [Book]
    let projectNames: [String]
    @Binding var selection: LibrarySidebarSelection
    let importProgress: Double
    let isImporting: Bool
    let openAcademicSearch: () -> Void
    let openResearchWorkspace: () -> Void
    let createCollection: () -> Void
    let showStorage: () -> Void
    let importFiles: () -> Void
    @State private var collectionToRename: String?
    @State private var collectionToDelete: String?
    @State private var renamedCollection = ""
    @State private var tagQuery = ""
    /// Tags and counts are worked out once per library change, not every time the sidebar redraws.
    @State private var summaryMemo = ViewMemo<BookArrayIdentity, LibrarySidebarSummary>()

    private var summary: LibrarySidebarSummary {
        summaryMemo.value(for: BookArrayIdentity(books: books)) { LibrarySidebarSummary(books) }
    }

    /// The tags to list: the most used, or those matching the search, plus the selected tag.
    private var shownTags: [String] {
        var shown = summary.tags(matching: tagQuery)
        if case .tag(let selected) = selection, !shown.contains(selected) { shown.insert(selected, at: 0) }
        return shown
    }

    #if os(macOS)
    private var listSelection: Binding<LibrarySidebarSelection> { $selection }
    #else
    /// iPadOS lists select through an optional binding; the sidebar always keeps a selection.
    private var listSelection: Binding<LibrarySidebarSelection?> {
        Binding(get: { selection }, set: { if let value = $0 { selection = value } })
    }
    #endif

    var body: some View {
        VStack(spacing: 0) {
            List(selection: listSelection) {
                Section("DISCOVER") {
                    Button(action: openAcademicSearch) {
                        SidebarActionLabel("Academic Search", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(.plain)
                    Button(action: openResearchWorkspace) {
                        SidebarActionLabel("Research Workspace", systemImage: "rectangle.3.group")
                    }
                    .buttonStyle(.plain)
                }

                Section("PERSONAL LIBRARY") {
                    Label("My Library", systemImage: "archivebox.fill")
                        .badge(books.count)
                        .tag(LibrarySidebarSelection.all)
                    Label("Recently Read", systemImage: "clock")
                        .tag(LibrarySidebarSelection.recentlyRead)
                    Label("Flagged", systemImage: "flag.fill")
                        .tag(LibrarySidebarSelection.flagged)
                    if summary.missingDetailsCount > 0 {
                        Label("Missing Title or Author", systemImage: "questionmark.text.page")
                            .badge(summary.missingDetailsCount)
                            .tag(LibrarySidebarSelection.missingDetails)
                    }
                    if summary.conflictCount > 0 {
                        Label("Sync Conflicts", systemImage: "arrow.triangle.merge")
                            .badge(summary.conflictCount)
                            .tag(LibrarySidebarSelection.conflicts)
                    }

                    DisclosureGroup {
                        if summary.tagCount == 0 {
                            Text("No tags yet").foregroundStyle(.secondary)
                        } else {
                            if summary.tagCount > LibrarySidebarSummary.shownTagLimit {
                                TextField("Find a tag", text: $tagQuery)
                                    .textFieldStyle(.roundedBorder)
                                    .autocorrectionDisabled()
                            }
                            ForEach(shownTags, id: \.self) { tag in
                                Label(tag, systemImage: "tag")
                                    .tag(LibrarySidebarSelection.tag(tag))
                            }
                            if summary.tagCount > LibrarySidebarSummary.shownTagLimit {
                                Text(tagQuery.isEmpty
                                     ? "Showing the \(LibrarySidebarSummary.shownTagLimit) most used of \(summary.tagCount) tags."
                                     : "Showing up to \(LibrarySidebarSummary.shownTagLimit) matching tags.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } label: {
                        Label("Tags", systemImage: "tag.fill")
                    }

                    DisclosureGroup {
                        ForEach(projectNames, id: \.self) { project in
                            Label(project, systemImage: "folder.fill")
                                .badge(summary.projectCounts[project] ?? 0)
                                .tag(LibrarySidebarSelection.project(project))
                                .dropDestination(for: String.self) { identifiers, _ in
                                    let ids = Set(identifiers.compactMap(UUID.init(uuidString:)))
                                    guard !ids.isEmpty else { return false }
                                    library.addToProject(project, ids: ids)
                                    return true
                                }
                                .contextMenu {
                                    Button("Rename…", systemImage: "pencil") {
                                        renamedCollection = project
                                        collectionToRename = project
                                    }
                                    Button("Delete Collection", systemImage: "trash", role: .destructive) {
                                        collectionToDelete = project
                                    }
                                }
                        }
                        if projectNames.isEmpty {
                            Text("No collections yet")
                                .foregroundStyle(.secondary)
                                .font(.caption)
                        }
                        Button(action: createCollection) {
                            SidebarActionLabel("New Collection…", systemImage: "plus")
                        }
                        .buttonStyle(.plain)
                    } label: {
                        Label("Collections", systemImage: "folder.fill")
                    }

                    DisclosureGroup {
                        ForEach(BookCategory.allCases) { category in
                            Label(category.rawValue, systemImage: "folder")
                                .tag(LibrarySidebarSelection.category(category))
                        }
                    } label: {
                        Label("Categories", systemImage: "folder")
                    }

                    DisclosureGroup {
                        ForEach(FictionGenre.allCases) { genre in
                            Label(genre.rawValue, systemImage: "books.vertical")
                                .tag(LibrarySidebarSelection.genre(genre))
                        }
                    } label: {
                        Label("Fiction Genres", systemImage: "books.vertical")
                    }

                    DisclosureGroup {
                        ForEach(ReferenceKind.allCases) { kind in
                            Label(kind.rawValue, systemImage: "doc.text")
                                .tag(LibrarySidebarSelection.referenceKind(kind))
                        }
                    } label: {
                        Label("Publication Types", systemImage: "doc.on.doc")
                    }

                    DisclosureGroup {
                        ForEach(BookFormat.allCases) { format in
                            Label(format.rawValue, systemImage: "doc")
                                .tag(LibrarySidebarSelection.format(format))
                        }
                    } label: {
                        Label("File Formats", systemImage: "doc.zipper")
                    }

                    DisclosureGroup {
                        ForEach(BookFlag.allCases) { flag in
                            Label {
                                Text(flag.rawValue)
                            } icon: {
                                Image(systemName: flag.systemImage)
                                    .symbolRenderingMode(.monochrome)
                                    .foregroundStyle(flag.color)
                            }
                            .tag(LibrarySidebarSelection.flag(flag))
                        }
                    } label: {
                        Label("Flag Colors", systemImage: "flag")
                    }
                }

            }
            .listStyle(.sidebar)

            Divider()
            ImportStatusFooter(
                progress: importProgress,
                isImporting: isImporting,
                importFiles: importFiles,
                showSettings: showStorage
            )
        }
        .navigationTitle("Brantly")
        .alert("Rename Collection", isPresented: Binding(
            get: { collectionToRename != nil },
            set: { if !$0 { collectionToRename = nil } }
        )) {
            TextField("Collection name", text: $renamedCollection)
            Button("Cancel", role: .cancel) { collectionToRename = nil }
            Button("Rename") {
                if let old = collectionToRename, library.renameCollection(old, to: renamedCollection) {
                    selection = .project(renamedCollection.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                collectionToRename = nil
            }
            .disabled(renamedCollection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog("Delete this collection?", isPresented: Binding(
            get: { collectionToDelete != nil },
            set: { if !$0 { collectionToDelete = nil } }
        )) {
            Button("Delete Collection", role: .destructive) {
                if let name = collectionToDelete {
                    library.deleteCollection(name)
                    selection = .all
                }
                collectionToDelete = nil
            }
            Button("Cancel", role: .cancel) { collectionToDelete = nil }
        } message: {
            Text("The collection membership is removed. Library items and files are kept.")
        }
    }
}

private struct SidebarActionLabel: View {
    let title: LocalizedStringResource
    let systemImage: String

    init(_ title: LocalizedStringResource, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        Label(title, systemImage: systemImage)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
    }
}

private struct NewLibraryCollectionView: View {
    @Environment(LibraryManager.self) private var library
    @Environment(\.dismiss) private var dismiss
    let selectedBookID: UUID?
    @State private var name = ""
    @State private var kind = CollectionKind.topic

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("New Collection")
                .font(.title2.bold())
            TextField("Collection name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(create)
            Picker("Type", selection: $kind) {
                ForEach(CollectionKind.allCases) { kind in
                    Text(kind.rawValue).tag(kind)
                }
            }
            Toggle("Add the selected library item", isOn: includeSelectedBinding)
                .disabled(selectedBookID == nil)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Create", action: create)
                    .buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 400)
    }

    @State private var includeSelected = true

    private var includeSelectedBinding: Binding<Bool> {
        Binding(get: { includeSelected && selectedBookID != nil }, set: { includeSelected = $0 })
    }

    private func create() {
        let ids = includeSelected ? Set([selectedBookID].compactMap { $0 }) : []
        library.createCollection(name, info: CollectionInfo(kind: kind), adding: ids)
        if library.errorMessage == nil { dismiss() }
    }
}

private struct ImportStatusFooter: View {
    let progress: Double
    let isImporting: Bool
    let importFiles: () -> Void
    let showSettings: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            if isImporting {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
            }
            HStack(spacing: 8) {
                Image(systemName: isImporting ? "arrow.down.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(isImporting ? .blue : .secondary)
                Text(isImporting ? "IMPORTING" : "IMPORT STATUS")
                    .font(.caption.weight(.semibold))
                Spacer()
                Button("Import files", systemImage: "plus", action: importFiles)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                Button("Library settings", systemImage: "gearshape.fill", action: showSettings)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, paneEdgeInset)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

private struct BookshelfContent: View {
    let books: [Book]
    let libraryIsEmpty: Bool
    let isImporting: Bool
    let importProgress: Double
    @Binding var sort: BookSortKey
    @Binding var ascending: Bool
    var modifiedDates: [UUID: Date] = [:]
    @Binding var grid: Bool
    @Binding var selection: Set<UUID>
    let importBooks: () -> Void
    var removeBooks: (Set<UUID>) -> Void = { _ in }
    var cleanUpBooks: (Set<UUID>) -> Void = { _ in }
    var findDetails: (Set<UUID>) -> Void = { _ in }
    /// Where a ⇧-click range starts in the grid.
    /// Which list columns are shown and in what order; drag a header to reorder, and the
    /// choice is remembered between launches.
    @AppStorage("libraryTableColumns") private var columnCustomization: TableColumnCustomization<Book>
    @State private var anchorID: UUID?
    /// On iPad, taps add and remove books from the selection instead of choosing one book,
    /// since there are no ⌘ and ⇧ keys to click with.
    @State private var isSelecting = false
    #if os(macOS)
    /// Lets ⌘A select every shown book once the grid has been clicked.
    @FocusState private var gridFocused: Bool
    #endif

    /// Table headers and the Sort By menu share one sort state.
    private var sortOrder: Binding<[BookColumnComparator]> {
        Binding(
            get: { [BookColumnComparator(sort, order: ascending ? .forward : .reverse)] },
            set: { newValue in
                guard let first = newValue.first else { return }
                if first.key != sort {
                    // A new column starts in its natural direction, as in Finder.
                    sort = first.key
                    ascending = first.key.defaultAscending
                } else {
                    ascending = first.order == .forward
                }
            })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            BookshelfHeader(count: books.count, sort: $sort, ascending: $ascending, grid: $grid,
                            isSelecting: $isSelecting, allSelected: !books.isEmpty && selection.count >= books.count && books.allSatisfy { selection.contains($0.id) },
                            selectAll: selectAll, deselectAll: { selection = [] })
                .padding(.horizontal, paneEdgeInset)
            if isImporting {
                ProgressView("Importing books…", value: importProgress)
                    .padding(.horizontal, paneEdgeInset)
            }
            if books.isEmpty {
                ScrollView {
                    VStack(spacing: 14) {
                        Image(systemName: "books.vertical").font(.largeTitle).foregroundStyle(.teal)
                        Text(libraryIsEmpty ? "Make room for your stories" : "No matching books")
                            .font(.title2)
                        Text(libraryIsEmpty ? "Import PDF, EPUB, AZW, AZW3, MOBI, or KEPUB files." : "Try another search or clear your filters.")
                            .foregroundStyle(.secondary)
                        Button("Import books", action: importBooks)
                            .buttonStyle(.borderedProminent)
                            .disabled(isImporting)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(24)
                }
                .frame(maxHeight: .infinity)
            } else if grid {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 140, maximum: 220), spacing: 16, alignment: .top)],
                        alignment: .leading,
                        spacing: 20
                    ) {
                        ForEach(books) { book in
                            Button { click(book) } label: {
                                BookCard(book: book, selected: selection.contains(book.id))
                            }
                            .buttonStyle(.plain)
                            .draggable(book.id.uuidString)
                            .help("\(book.title) — \(book.author)")
                            .accessibilityAddTraits(selection.contains(book.id) ? .isSelected : [])
                            .contextMenu {
                                selectionMenu(selection.contains(book.id) ? selection : [book.id])
                            }
                        }
                    }
                    .padding(.horizontal, paneEdgeInset)
                    .padding(.bottom, 16)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                #if os(macOS)
                .focusable()
                .focusEffectDisabled()
                .focused($gridFocused)
                .onCommand(#selector(NSText.selectAll(_:)), perform: selectAll)
                #endif
            } else {
                Table(books, selection: $selection, sortOrder: sortOrder, columnCustomization: $columnCustomization) {
                    TableColumn("Name", sortUsing: BookColumnComparator(.name)) { book in
                        Text(book.title).lineLimit(2).help(book.title)
                            #if os(iOS)
                            // List rows start 16 points in; line them up with the header above.
                            .padding(.leading, paneEdgeInset - 16)
                            #endif
                    }
                    .width(min: 160, ideal: 260)
                    .customizationID("name")
                    TableColumn("Author", sortUsing: BookColumnComparator(.author)) { Text($0.author).lineLimit(1) }
                        .width(min: 90, ideal: 150)
                        .customizationID("author")
                    TableColumn("Publication", sortUsing: BookColumnComparator(.publication)) { Text($0.research.container).lineLimit(1) }
                        .width(min: 80, ideal: 150)
                        .customizationID("publication")
                    TableColumn("Type", sortUsing: BookColumnComparator(.type)) { Text($0.research.kind.rawValue) }
                        .width(min: 60, ideal: 100)
                        .customizationID("type")
                    TableColumn("Published", sortUsing: BookColumnComparator(.publicationDate)) { Text($0.publicationDateText ?? "") }
                        .width(min: 60, ideal: 80)
                        .customizationID("published")
                    TableColumn("Date Added", sortUsing: BookColumnComparator(.dateAdded)) { book in
                        Text(book.addedDate.formatted(date: .abbreviated, time: .shortened))
                    }
                    .width(min: 90, ideal: 175)
                    .customizationID("dateAdded")
                    TableColumn("Date Modified", sortUsing: BookColumnComparator(.dateModified)) { book in
                        Text(modifiedDates[book.id]?.formatted(date: .abbreviated, time: .shortened) ?? "—")
                    }
                    .width(min: 90, ideal: 175)
                    .customizationID("dateModified")
                    TableColumn("Last Read", sortUsing: BookColumnComparator(.lastRead)) { book in
                        Text(book.lastOpenDate?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
                            .foregroundStyle(book.lastOpenDate == nil ? .secondary : .primary)
                    }
                    .width(min: 80, ideal: 175)
                    .customizationID("lastRead")
                    TableColumn("Size", sortUsing: BookColumnComparator(.size)) { book in
                        Text(ByteCountFormatter.string(fromByteCount: book.fileSize, countStyle: .file)).monospacedDigit()
                    }
                    .width(min: 60, ideal: 80)
                    .customizationID("size")
                    TableColumn("Kind", sortUsing: BookColumnComparator(.kind)) { Text($0.kindLabel) }
                        .width(min: 44, ideal: 60)
                        .customizationID("kind")
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if !ids.isEmpty { selectionMenu(ids) }
                }
                #if os(iOS)
                // iPadOS tables choose several rows only in edit mode, which shows checkmarks.
                .environment(\.editMode, .constant(isSelecting ? .active : .inactive))
                #endif
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.top, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        #if os(macOS)
        .onDeleteCommand { if !selection.isEmpty { removeBooks(selection) } }
        #endif
    }

    /// Plain click selects one book; ⌘-click toggles; ⇧-click extends from the last clicked book.
    private func click(_ book: Book) {
        #if os(macOS)
        let flags = NSEvent.modifierFlags
        let toggles = flags.contains(.command), extends = flags.contains(.shift)
        gridFocused = true
        #else
        // iPadOS has no global modifier state; Select mode makes taps add and remove books.
        let toggles = isSelecting, extends = false
        #endif
        if toggles {
            if selection.contains(book.id) { selection.remove(book.id) } else { selection.insert(book.id) }
            anchorID = book.id
        } else if extends, let anchorID,
                  let start = books.firstIndex(where: { $0.id == anchorID }),
                  let end = books.firstIndex(where: { $0.id == book.id }) {
            selection = Set(books[min(start, end)...max(start, end)].map(\.id))
        } else {
            selection = [book.id]
            anchorID = book.id
        }
    }

    /// Selects every book the shelf shows, leaving out books hidden by filters or search.
    private func selectAll() {
        selection = Set(books.map(\.id))
    }

    @ViewBuilder
    private func selectionMenu(_ ids: Set<UUID>) -> some View {
        Button(ids.count == 1 ? "Find Title and Author…" : "Find Titles and Authors for \(ids.count) Items…",
               systemImage: "text.magnifyingglass") { findDetails(ids) }
        Button(ids.count == 1 ? "Clean Up Metadata by ISBN…" : "Clean Up Metadata by ISBN for \(ids.count) Books…",
               systemImage: "wand.and.stars") { cleanUpBooks(ids) }
        Divider()
        Button(ids.count == 1 ? "Remove from Library…" : "Remove \(ids.count) Items from Library…",
               systemImage: "trash", role: .destructive) { removeBooks(ids) }
    }
}

private struct BookshelfHeader: View {
    let count: Int
    @Binding var sort: BookSortKey
    @Binding var ascending: Bool
    @Binding var grid: Bool
    @Binding var isSelecting: Bool
    let allSelected: Bool
    let selectAll: () -> Void
    let deselectAll: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 20) {
                heading.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                controls.fixedSize()
            }
            VStack(alignment: .leading, spacing: 12) {
                heading
                HStack {
                    controls
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Your bookshelf").font(.system(.largeTitle, design: .serif)).bold()
            Text("\(count) books").foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            // Finder's View ▸ Sort By menu: field groups, then direction.
            Menu {
                ForEach(BookSortKey.menuGroups, id: \.self) { group in
                    Section {
                        ForEach(group) { key in
                            Toggle(key.rawValue, isOn: Binding(
                                get: { sort == key },
                                set: { if $0 { sort = key; ascending = key.defaultAscending } }))
                        }
                    }
                }
                Section {
                    Picker("Order", selection: $ascending) {
                        Text("Ascending").tag(true)
                        Text("Descending").tag(false)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            } label: {
                Label("Sort By: \(sort.rawValue)", systemImage: ascending ? "arrow.up" : "arrow.down")
                    .labelStyle(.titleAndIcon)
            }
            .fixedSize()
            .help("Sort by \(sort.rawValue.lowercased()), \(ascending ? "ascending" : "descending")")
            Button { grid.toggle() } label: {
                Label(grid ? "Show list" : "Show grid", systemImage: grid ? "list.bullet" : "square.grid.2x2")
            }
            .labelStyle(.iconOnly)
            .help(grid ? "Show list" : "Show grid")
            #if os(iOS)
            if isSelecting {
                Button(allSelected ? "Deselect All" : "Select All") {
                    if allSelected { deselectAll() } else { selectAll() }
                }
                Button("Done") { isSelecting = false }
                    .bold()
            } else {
                Button("Select") { isSelecting = true }
                    .disabled(count == 0)
            }
            #endif
        }
    }
}

private struct BookCard: View {
    @Environment(LibraryManager.self) private var library
    let book: Book
    let selected: Bool
    @State private var coverImage: PlatformImage?

    private var color: Color {
        switch book.category {
        case .fiction: .teal
        case .nonFiction: .indigo
        case .academic: .brown
        case .reference: .purple
        case .uncategorized: .gray
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RoundedRectangle(cornerRadius: 10)
                .fill(color.gradient)
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: "book.closed")
                            Spacer()
                            Text(book.kindLabel).font(.caption2).bold()
                        }
                        Spacer(minLength: 8)
                        Text(book.title).font(.system(.headline, design: .serif)).bold().lineLimit(4)
                        Rectangle().frame(width: 30, height: 2)
                        Text(book.author).font(.caption).lineLimit(2)
                    }
                    .padding(16)
                    .foregroundStyle(.white)
                }
                .overlay(alignment: .leading) {
                    Rectangle().fill(.black.opacity(0.12)).frame(width: 5).padding(.leading, 4)
                }
                .overlay {
                    if let coverImage {
                        Image(platformImage: coverImage)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
            HStack {
                Text(book.title).font(.headline).lineLimit(2, reservesSpace: true)
                Spacer(minLength: 4)
                if let flag = book.flag {
                    Image(systemName: flag.systemImage)
                        .foregroundStyle(flag.color)
                        .accessibilityLabel("\(flag.rawValue) flag")
                }
            }
            Text(book.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if let rating = book.rating, rating > 0 {
                HStack(spacing: 2) {
                    ForEach(1...5, id: \.self) { value in
                        Image(systemName: value <= rating ? "star.fill" : "star")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.yellow)
                .accessibilityLabel("Rated \(rating) out of 5")
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(10)
        .background(selected ? Color.teal.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .task(id: library.coverKey(for: book)) {
            coverImage = await library.coverThumbnailData(for: book).flatMap(PlatformImage.init(data:))
        }
    }
}

struct EditMetadataView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryManager.self) private var library
    @State private var tags: String
    @State private var draft: Book
    @State private var isLoadingMetadata = false
    @State private var metadataMessage: String?
    /// The saved cover, shown until a lookup finds a new one.
    @State private var storedCover: PlatformImage?
    let compact: Bool
    let close: (() -> Void)?
    /// The category and genre the save compares against; a fresh automatic suggestion replaces the originals
    /// so accepting it does not count as a manual choice.
    @State private var baselineCategory: BookCategory
    @State private var baselineGenre: FictionGenre?

    init(book: Book, compact: Bool = false, close: (() -> Void)? = nil) {
        _draft = State(initialValue: book)
        _tags = State(initialValue: book.tags.joined(separator: ", "))
        self.compact = compact
        self.close = close
        _baselineCategory = State(initialValue: book.category)
        _baselineGenre = State(initialValue: book.genre)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Find metadata") {
                    HStack {
                        Button("Scan file + ISBN lookup") { loadMetadata(online: false) }
                            .disabled(!draft.hasFile)
                        Button("Look up ISBN") { loadMetadata(online: true) }
                            .disabled(BookMetadataService.normalizedISBN(draft.isbn ?? "") == nil)
                        if isLoadingMetadata { ProgressView().controlSize(.small) }
                    }
                    .disabled(isLoadingMetadata)
                    Text("Reads embedded metadata, then the first two PDF pages (with OCR when needed) or EPUB sections. A unique, valid ISBN is sent to Open Library to fill gaps. Review before saving.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let metadataMessage { Text(metadataMessage).font(.callout) }
                }
                Section("Work") {
                    TextField("Title", text: $draft.title)
                }
                Section(draft.research.kind == .report ? "Authors or issuing organization" : "Authors") {
                    ContributorListEditor(names: $draft.author, role: "author")
                }
                ResearchMetadataFields(draft: $draft)
                Section("Library organization") {
                    Picker("Category", selection: $draft.category) {
                        ForEach(BookCategory.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if draft.category == .fiction {
                        Picker("Fiction genre", selection: $draft.genre) {
                            Text("Not assigned").tag(nil as FictionGenre?)
                            ForEach(FictionGenre.allCases) { Text($0.rawValue).tag(Optional($0)) }
                        }
                    }
                    if draft.categoryIsUserAssigned || draft.genreIsUserAssigned || draft.category == .uncategorized {
                        Button("Suggest Category Automatically") { suggestCategory() }
                            .help("Choose the category from this record’s subjects, publisher, and identifiers, and keep it updated by future lookups")
                    }
                    TextField("Keywords or tags, separated by commas", text: $tags)
                    LabeledContent("Rating") {
                        StarRatingControl(rating: Binding(get: { draft.rating ?? 0 }, set: { draft.rating = $0 }))
                    }
                    LabeledContent("Flag") { BookFlagPicker(flag: $draft.flag) }
                }
                Section("Publication details") {
                    TextField("Series", text: Binding(get: { draft.series ?? "" }, set: { draft.series = $0 }))
                    TextField("ISBN", text: Binding(get: { draft.isbn ?? "" }, set: { draft.isbn = $0 }))
                    TextField("Publication place", text: Binding(get: { draft.publicationPlace ?? "" }, set: { draft.publicationPlace = $0 }))
                    TextField("Copyright year", text: Binding(get: { draft.copyrightYear ?? "" }, set: { draft.copyrightYear = $0 }))
                    TextField("Publisher", text: Binding(get: { draft.publisher ?? "" }, set: { draft.publisher = $0 }))
                    LabeledContent("Publication date") {
                        TextField("YYYY or YYYY-MM-DD", text: Binding(
                            get: { draft.publicationDateText ?? "" },
                            set: { draft.publicationDateText = $0 }
                        ))
                    }
                }
                Section("Summary and cover") {
                    if let image = draft.coverData.flatMap(PlatformImage.init(data:)) ?? storedCover {
                        Image(platformImage: image).resizable().scaledToFit().frame(height: 120)
                            .accessibilityLabel("Extracted cover preview")
                    }
                    TextField("Description or abstract", text: Binding(
                        get: { draft.description ?? "" },
                        set: { draft.description = $0 }
                    ), axis: .vertical)
                    .lineLimit(3...8)
                }
            }
            .formStyle(.grouped)
            #if os(iOS)
            // Inline in the details pane, the grouped backdrop reached up behind the floating
            // tabs; the sections sit on the pane's own background instead.
            .scrollContentBackground(compact ? .hidden : .automatic)
            #endif
            .textFieldStyle(.roundedBorder)
            .padding(.horizontal, 12)
            .disabled(isLoadingMetadata)
            .task(id: draft.id) { storedCover = await library.coverData(for: draft).flatMap(PlatformImage.init(data:)) }
            .navigationTitle("Edit metadata")
            .toolbar {
                if !compact {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { finish() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save", action: save)
                            .disabled(!canSave)
                    }
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if compact {
                HStack {
                    Button("Cancel") { finish() }
                    Spacer()
                    Button("Save", action: save)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canSave)
                }
                .padding(.vertical, 12)
                .padding(.horizontal, paneEdgeInset)
                // Stay below the Details, Related Work and Notes tabs, which float over the
                // top of the pane on iPadOS, rather than extending behind them.
                .background(.bar, ignoresSafeAreaEdges: [])
                .overlay(alignment: .bottom) { Divider() }
            }
        }
        .frame(minWidth: compact ? 360 : 700, idealWidth: compact ? 400 : 700,
               minHeight: compact ? 500 : 760, idealHeight: 760)
    }

    private var canSave: Bool {
        !isLoadingMetadata && !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func save() {
        draft.tags = Array(Set(tags.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty })).sorted()
        if draft.category != baselineCategory { draft.categoryIsUserAssigned = true }
        if draft.genre != baselineGenre { draft.genreIsUserAssigned = true }
        // Genres describe fiction only.
        if draft.category != .fiction {
            draft.genre = nil
            draft.genreIsUserAssigned = false
        }
        library.updateBook(draft)
        if library.errorMessage == nil { finish() }
    }

    private func finish() {
        if let close { close() } else { dismiss() }
    }

    /// Returns the category and genre to automatic suggestions, using the current draft's metadata.
    private func suggestCategory() {
        var record = draft
        record.tags = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        record.categoryIsUserAssigned = false
        record.genreIsUserAssigned = false
        record = BookCategorySuggester.applySuggestions(to: record)
        draft.category = record.category
        draft.genre = record.genre
        draft.categoryIsUserAssigned = false
        draft.genreIsUserAssigned = false
        baselineCategory = record.category
        baselineGenre = record.genre
    }

    private func loadMetadata(online: Bool) {
        isLoadingMetadata = true
        metadataMessage = nil
        let snapshot = draft
        Task {
            defer { isLoadingMetadata = false }
            do {
                let metadata: ExtractedMetadata
                if online {
                    metadata = try await OpenLibraryService().fetchMetadata(isbn: snapshot.isbn ?? "")
                } else {
                    metadata = try await BookMetadataService.extract(url: URL(fileURLWithPath: snapshot.filePath), format: snapshot.format)
                }
                draft = metadata.applying(to: draft)
                metadataMessage = (metadata.lookupMessage ?? "Available fields loaded; no unique ISBN was found for automatic lookup.") + " Review before saving."
            } catch {
                metadataMessage = error.localizedDescription
            }
        }
    }

}

#Preview {
    LibraryView().environment(LibraryManager()).environment(FileImporter()).environment(ReaderWorkspace())
        .frame(width: 900, height: 600)
}

private struct BookshelfLayoutPreview: View {
    @State private var sort = BookSortKey.dateAdded
    @State private var ascending = false
    @State private var grid: Bool
    @State private var selection: Set<UUID> = []
    init(grid: Bool = true) { _grid = State(initialValue: grid) }
    private let books = [
        Book(title: "The Long Way to a Small, Angry Planet", author: "Becky Chambers", format: .epub, filePath: "", fileSize: 0, addedDate: .now),
        Book(title: "Dune", author: "Frank Herbert", format: .azw3, filePath: "", fileSize: 0, addedDate: .now),
        Book(title: "An Illustrated Guide to the Natural World", author: "A very long author name for layout verification", format: .pdf, filePath: "", fileSize: 0, addedDate: .now, category: .reference)
    ]

    var body: some View {
        BookshelfContent(books: books, libraryIsEmpty: false, isImporting: false, importProgress: 0,
                         sort: $sort, ascending: $ascending, grid: $grid, selection: $selection, importBooks: {})
    }
}

#Preview("Narrow bookshelf") {
    BookshelfLayoutPreview().frame(width: 350, height: 600)
}

#Preview("Wide bookshelf") {
    BookshelfLayoutPreview().frame(width: 760, height: 650)
}

#Preview("Bookshelf list") {
    BookshelfLayoutPreview(grid: false).frame(width: 1100, height: 400)
}

#Preview("Metadata editor") {
    EditMetadataView(book: Book(title: "A book or article", author: "Author", format: .pdf,
                               filePath: "", fileSize: 0, addedDate: .now))
        .environment(LibraryManager())
}
