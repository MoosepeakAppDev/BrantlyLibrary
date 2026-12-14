import SwiftUI
import PDFKit
import Observation
import CryptoKit

enum ReaderMarkupTool: String, CaseIterable, Identifiable {
    case select = "Select", highlight = "Highlight", underline = "Underline", strikeOut = "Strikethrough"
    var id: Self { self }
    var subtype: PDFAnnotationSubtype? {
        switch self {
        case .select: nil
        case .highlight: .highlight
        case .underline: .underline
        case .strikeOut: .strikeOut
        }
    }
}

@MainActor @Observable
final class PDFReaderSession {
    let view = MarkupPDFView()
    let epub = EPUBReaderSession()

    init() {
        view.readerSession = self
    }
    var errorMessage: String?
    var entries: [ReaderEntry] = []
    private var url: URL?
    private var bookID: UUID?
    private var annotationStore: ReaderAnnotationStore?
    private var fingerprint: SHA256.Digest?
    private var savedData: Data?
    private var undoHistory: [Data] = []
    var canUndo = false
    var note = ""
    var showNotebook = false
    var showAIReading = false
    var showMetadata = false
    var hasSelection = false
    /// True while a book that is only in the cloud is being downloaded for reading.
    var isDownloading = false
    var markupColor = Color.yellow
    var markupTool = ReaderMarkupTool.select

    var selectedText: String? {
        let text = view.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    /// The page being read (1-based) and the page total, kept current for the toolbar.
    var pageNumber = 1
    var pageCount = 0

    func updatePageState() {
        pageCount = view.document?.pageCount ?? 0
        pageNumber = currentPageNumber ?? 1
    }

    func observePage() async {
        let changes = NotificationCenter.default.notifications(named: .PDFViewPageChanged, object: view)
        updatePageState()
        for await _ in changes {
            if Task.isCancelled { return }
            updatePageState()
        }
    }

    /// Jumps to a page given as a printed page label (such as "iv" or "212") or a plain page
    /// number. Labels win, since a book's printed numbers often differ from the PDF's order.
    func goToPage(_ input: String) -> Bool {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let document = view.document else { return false }
        let indices = 0..<document.pageCount
        if let index = indices.first(where: { document.page(at: $0)?.label?.caseInsensitiveCompare(text) == .orderedSame }) {
            go(to: index)
            return true
        }
        guard let number = Int(text), (1...max(document.pageCount, 1)).contains(number) else { return false }
        go(to: number - 1)
        return true
    }

    var currentPageNumber: Int? {
        guard let document = view.document, let page = view.currentPage else { return nil }
        return document.index(for: page) + 1
    }

    var currentPageText: String? {
        view.currentPage?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func documentPages() -> [PDFTextPage] {
        guard let document = view.document else { return [] }
        return (0..<document.pageCount).compactMap { index in
            guard let text = document.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return nil }
            return PDFTextPage(number: index + 1, text: text)
        }
    }

    var currentScale: CGFloat = 1.0
    var isAutoScaled: Bool = true
    var canZoomIn: Bool = true
    var canZoomOut: Bool = true
    var displayMode: PDFDisplayMode = .singlePageContinuous

    var zoomDescription: String {
        let pct = Int(round(currentScale * 100))
        if isAutoScaled {
            return "Fit (\(pct)%)"
        } else {
            return "\(pct)%"
        }
    }

    func updateScaleState() {
        currentScale = view.scaleFactor
        isAutoScaled = view.autoScales
        canZoomIn = view.canZoomIn
        canZoomOut = view.canZoomOut
        displayMode = view.displayMode
    }

    func observeScale() async {
        let changes = NotificationCenter.default.notifications(named: .PDFViewScaleChanged, object: view)
        updateScaleState()
        for await _ in changes {
            if Task.isCancelled { return }
            updateScaleState()
        }
    }

    func zoomIn() {
        view.autoScales = false
        view.zoomIn(nil)
        updateScaleState()
    }

    func zoomOut() {
        view.autoScales = false
        view.zoomOut(nil)
        updateScaleState()
    }

    func zoomTo(scale: CGFloat) {
        view.autoScales = false
        view.scaleFactor = min(max(scale, view.minScaleFactor), view.maxScaleFactor)
        updateScaleState()
    }

    func zoomToFit() {
        view.autoScales = true
        updateScaleState()
    }

    func zoomToActualSize() {
        view.autoScales = false
        view.scaleFactor = 1.0
        updateScaleState()
    }

    func setDisplayMode(_ mode: PDFDisplayMode) {
        displayMode = mode
        view.displayMode = mode
        #if os(iOS)
        // Page-by-page layouts use PDFKit's page view controller, which turns pages with a swipe.
        let paged = mode == .singlePage || mode == .twoUp
        // Horizontal turns pages sideways; continuous layouts keep scrolling vertically.
        view.displayDirection = paged ? .horizontal : .vertical
        view.usePageViewController(paged, withViewOptions: nil)
        #endif
        updateScaleState()
    }

    func finishMarkupSelection() {
        guard let style = markupTool.subtype, errorMessage == nil,
              let text = view.currentSelection?.string,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        applyMarkup(style, color: PlatformColor(markupColor))
    }

    func updateSelectionState() {
        hasSelection = !(view.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    func observeSelection() async {
        let changes = NotificationCenter.default.notifications(named: .PDFViewSelectionChanged, object: view)
        updateSelectionState()
        for await _ in changes {
            if Task.isCancelled { return }
            updateSelectionState()
            scheduleAutoMarkup()
        }
    }

    #if os(iOS)
    private var autoMarkup: Task<Void, Never>?
    #endif

    /// On iPadOS an active markup tool marks a selection once it stops changing, since there
    /// is no mouse-up to signal that dragging the selection handles has finished.
    private func scheduleAutoMarkup() {
        #if os(iOS)
        autoMarkup?.cancel()
        guard markupTool.subtype != nil, hasSelection else { return }
        autoMarkup = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            self?.finishMarkupSelection()
        }
        #endif
    }

    /// Downloads the book first when it is only in the cloud, then opens it.
    func open(_ book: Book, libraryDirectory: URL? = nil) async {
        guard url == nil else { return }
        let fileURL = URL(fileURLWithPath: book.filePath)
        isDownloading = true
        defer { isDownloading = false }
        do { try await CloudFile.ensureLocal(fileURL) }
        catch {
            errorMessage = "This PDF could not be downloaded: \(error.localizedDescription)"
            return
        }
        load(book, libraryDirectory: libraryDirectory)
    }

    func load(_ book: Book, libraryDirectory: URL? = nil) {
        guard url == nil else { return }
        let fileURL = URL(fileURLWithPath: book.filePath)
        guard let bytes = try? Data(contentsOf: fileURL), let document = ReadingPaperPageProvider.document(data: bytes), !document.isLocked else {
            errorMessage = "This PDF could not be opened. It may be damaged or password protected."
            return
        }
        bookID = book.id
        if let libraryDirectory { annotationStore = ReaderAnnotationStore(libraryDirectory: libraryDirectory) }
        fingerprint = SHA256.hash(data: bytes)
        savedData = bytes
        undoHistory = []
        canUndo = false
        url = fileURL
        view.document = document
        view.minScaleFactor = 0.2
        view.maxScaleFactor = 5.0
        view.autoScales = true
        #if os(iOS)
        // iPadOS opens PDFs as swipeable pages; Page layout in the reader menu offers scrolling.
        setDisplayMode(.singlePage)
        #else
        view.displayMode = .singlePageContinuous
        #endif
        view.displaysPageBreaks = true
        view.displaysAsBook = true
        updateScaleState()
        updatePageState()
        refreshEntries()
    }

    /// Redraws the pages after the reading paper changes. PDFKit keeps showing pages it has
    /// already drawn, so the document is attached again at the same place and zoom.
    func refreshPaper() {
        guard let document = view.document else { return }
        let destination = view.currentDestination
        let autoScales = view.autoScales
        let scale = view.scaleFactor
        view.document = nil
        view.document = document
        view.autoScales = autoScales
        if !autoScales { view.scaleFactor = scale }
        if let destination { view.go(to: destination) }
        updateScaleState()
        updatePageState()
    }

    func reload(_ book: Book) {
        url = nil
        fingerprint = nil
        view.document = nil
        entries = []
        errorMessage = nil
        load(book)
    }

    func highlight() { applyMarkup(.highlight, color: .systemYellow) }

    func applyMarkup(_ style: PDFAnnotationSubtype, color: PlatformColor) {
        guard let selection = view.currentSelection, let text = selection.string, !text.isEmpty else {
            errorMessage = "Select some text in the PDF first."
            return
        }
        var additions: [(PDFPage, PDFAnnotation)] = []
        for line in selection.selectionsByLine() {
            for page in line.pages {
                let annotation = PDFAnnotation(bounds: line.bounds(for: page), forType: style, withProperties: nil)
                annotation.color = style == .highlight ? color.withAlphaComponent(0.5) : color
                annotation.contents = line.string
                annotation.userName = "Brantly"
                annotation.setValue(UUID().uuidString, forAnnotationKey: PDFAnnotationKey(rawValue: "BrantlyID"))
                annotation.setValue(Date().timeIntervalSince1970, forAnnotationKey: PDFAnnotationKey(rawValue: "BrantlyCreated"))
                page.addAnnotation(annotation)
                additions.append((page, annotation))
            }
        }
        if save(additions) { view.clearSelection() }
    }

    func addNote(_ text: String) -> Bool {
        guard let page = view.currentPage else { return false }
        let bounds = page.bounds(for: .cropBox)
        let annotation = PDFAnnotation(bounds: CGRect(x: bounds.minX + 20, y: bounds.maxY - 44, width: 24, height: 24), forType: .text, withProperties: nil)
        annotation.contents = text
        annotation.userName = "Brantly"
        annotation.setValue(UUID().uuidString, forAnnotationKey: PDFAnnotationKey(rawValue: "BrantlyID"))
        annotation.setValue(Date().timeIntervalSince1970, forAnnotationKey: PDFAnnotationKey(rawValue: "BrantlyCreated"))
        annotation.color = .systemTeal
        page.addAnnotation(annotation)
        return save([(page, annotation)])
    }

    @discardableResult
    private func save(_ additions: [(PDFPage, PDFAnnotation)], recordUndo: Bool = true) -> Bool {
        do {
            guard let url, let data = view.document?.dataRepresentation() else {
                throw CocoaError(.fileWriteUnknown)
            }
            // Only the library's managed copy is annotated; the imported original is untouched.
            var coordinationError: NSError?
            var writeError: Error?
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { coordinatedURL in
                do {
                    let current = try Data(contentsOf: coordinatedURL)
                    guard let fingerprint, SHA256.hash(data: current) == fingerprint else {
                        throw LibraryStorageError.changed
                    }
                    let history = coordinatedURL.deletingLastPathComponent().appendingPathComponent("AnnotationHistory", isDirectory: true)
                    try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
                    let backup = history.appendingPathComponent(coordinatedURL.deletingPathExtension().lastPathComponent + "-" + UUID().uuidString + ".pdf")
                    try current.write(to: backup, options: .atomic)
                    try data.write(to: coordinatedURL, options: .atomic)
                } catch { writeError = error }
            }
            if let coordinationError { throw coordinationError }
            if let writeError { throw writeError }
            if recordUndo, let savedData {
                undoHistory.append(savedData)
                if undoHistory.count > 20 { undoHistory.removeFirst() }
            }
            savedData = data
            canUndo = !undoHistory.isEmpty
            fingerprint = SHA256.hash(data: data)
            refreshEntries()
            return true
        } catch {
            for (page, annotation) in additions { page.removeAnnotation(annotation) }
            if let savedData { view.document = ReadingPaperPageProvider.document(data: savedData) }
            refreshEntries()
            errorMessage = "Could not save annotation: \(error.localizedDescription)"
            return false
        }
    }

    private func refreshEntries() {
        guard let document = view.document else { return }
        var result: [ReaderEntry] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            for annotation in page.annotations where annotation.userName == "Brantly" {
                result.append(ReaderEntry(page: index, text: annotation.contents ?? "", annotationType: annotation.type ?? "Text", annotation: annotation))
            }
        }
        entries = result
        persistPDFAnnotationIndex(result)
    }

    private func persistPDFAnnotationIndex(_ entries: [ReaderEntry]) {
        guard let annotationStore, let bookID else { return }
        let records = entries.map { entry in
            let annotation = entry.annotation
            let identifier = (annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "BrantlyID")) as? String)
                .flatMap(UUID.init(uuidString:)) ?? UUID()
            let timestamp = annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "BrantlyCreated")) as? TimeInterval
            let created = timestamp.map(Date.init(timeIntervalSince1970:)) ?? Date()
            return ReaderAnnotation(
                id: identifier,
                bookID: bookID,
                pageIndex: entry.page,
                quote: annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "BrantlyQuote")) as? String ?? entry.text,
                note: entry.comment,
                created: created,
                style: entry.annotationType.lowercased(),
                tags: entry.tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            )
        }
        do {
            try annotationStore.save(records, bookID: bookID, replacing: .pdf)
        } catch {
            errorMessage = "The PDF was saved, but its searchable annotation index could not be updated: \(error.localizedDescription)"
        }
    }

    func undoMarkup() {
        guard let previous = undoHistory.last, let document = ReadingPaperPageProvider.document(data: previous) else { return }
        let page = view.currentPage.flatMap { view.document?.index(for: $0) }
        view.document = document
        if save([], recordUndo: false) {
            undoHistory.removeLast()
            canUndo = !undoHistory.isEmpty
        }
        if let page { go(to: page) }
    }

    func delete(_ entry: ReaderEntry) {
        guard let page = view.document?.page(at: entry.page) else { return }
        page.removeAnnotation(entry.annotation)
        _ = save([])
    }

    func edit(_ entry: ReaderEntry, comment: String, tags: String, color: PlatformColor) {
        let annotation = entry.annotation
        if annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "BrantlyQuote")) == nil {
            annotation.setValue(annotation.contents ?? "", forAnnotationKey: PDFAnnotationKey(rawValue: "BrantlyQuote"))
        }
        annotation.setValue(comment, forAnnotationKey: PDFAnnotationKey(rawValue: "BrantlyComment"))
        annotation.setValue(tags, forAnnotationKey: PDFAnnotationKey(rawValue: "BrantlyTags"))
        annotation.color = entry.annotationType == "Highlight" ? color.withAlphaComponent(0.5) : color
        _ = save([])
    }

    func go(to page: Int) {
        if let target = view.document?.page(at: page) { view.go(to: target) }
    }
}

struct ReaderEntry: Identifiable {
    let id = UUID()
    let page: Int
    let text: String
    let annotationType: String
    let annotation: PDFAnnotation
    var comment: String { annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "BrantlyComment")) as? String ?? "" }
    var tags: String { annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "BrantlyTags")) as? String ?? "" }
    var symbol: String {
        switch annotationType {
        case "Highlight": "highlighter"
        case "Underline": "underline"
        case "StrikeOut": "strikethrough"
        default: "note.text"
        }
    }
}

struct ReaderView: View {
    @Environment(LibraryManager.self) private var library
    let book: Book
    @Bindable var session: PDFReaderSession
    let close: () -> Void
    let dockSide: () -> Void
    let dockBelow: () -> Void
    let detach: (() -> Void)?
    let fullScreen: (() -> Void)?
    let isFocused: Bool
    let toggleFocus: () -> Void
    @State private var editingAnnotation: ReaderEntry?
    @State private var readerChromeVisible = true
    @State private var chromeActivity = 0
    @AppStorage(ReadingPaper.storageKey) private var paper = ReadingPaper.white

    var body: some View {
        VStack(spacing: 0) {
            if !isFocused || readerChromeVisible {
                ReaderToolbarRow {
            HStack(spacing: 8) {
                if isFocused {
                    if book.format == .pdf {
                        ReaderZoomControl(session: session)
                        ReaderPageControl(session: session)
                        ReadingPaperMenu().touchTarget()
                    }
                    Spacer()
                    Text(book.title).font(.headline).lineLimit(1)
                    Spacer()
                    Button {
                        toggleFocus()
                    } label: {
                        Label("Exit Focus", systemImage: "arrow.down.right.and.arrow.up.left")
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.borderedProminent)
                    .touchTarget()
                    .help("Return to the library")
                } else {
                Menu {
                    Button("Dock beside library", action: dockSide)
                    Button("Dock below library", action: dockBelow)
                    if let detach { Button("Open in separate window", action: detach) }
                    if let fullScreen { Button("Toggle full screen", action: fullScreen) }
                    if book.format == .pdf {
                        Divider()
                        Menu("Page layout") {
                            Button {
                                session.setDisplayMode(.singlePageContinuous)
                            } label: {
                                HStack {
                                    Text("Continuous scroll")
                                    if session.displayMode == .singlePageContinuous { Image(systemName: "checkmark") }
                                }
                            }
                            Button {
                                session.setDisplayMode(.singlePage)
                            } label: {
                                HStack {
                                    Text("Single page")
                                    if session.displayMode == .singlePage { Image(systemName: "checkmark") }
                                }
                            }
                            Button {
                                session.setDisplayMode(.twoUp)
                            } label: {
                                HStack {
                                    Text("Two pages")
                                    if session.displayMode == .twoUp { Image(systemName: "checkmark") }
                                }
                            }
                            Button {
                                session.setDisplayMode(.twoUpContinuous)
                            } label: {
                                HStack {
                                    Text("Two pages continuous")
                                    if session.displayMode == .twoUpContinuous { Image(systemName: "checkmark") }
                                }
                            }
                        }
                        Button("Reload PDF from disk") { session.reload(book) }
                    }
                    Divider()
                    Button("Close reader", action: close)
                } label: {
                    Label("Reader layout", systemImage: "rectangle.split.2x1")
                }
                .touchTarget()
                .help("Layout options")

                if book.format == .pdf {
                    ReaderZoomControl(session: session)
                    ReaderPageControl(session: session)
                    ReadingPaperMenu().touchTarget()
                }

                Spacer()
                Text(book.title).font(.headline).lineLimit(1)
                Spacer()

                if book.format == .pdf {
                    Button("Undo markup", systemImage: "arrow.uturn.backward") { session.undoMarkup() }
                        .disabled(!session.canUndo)
                        .touchTarget()
                        .help("Undo markup")
                    Button { session.showAIReading.toggle() } label: { Label("AI Reading and Review", systemImage: "sparkles") }
                        .touchTarget()
                        .help("Toggle local AI reading tools")
                }
                if book.format == .pdf || book.format == .epub || book.format == .kepub {
                    Button { session.showNotebook.toggle() } label: { Label("Notebook", systemImage: "note.text") }
                        .touchTarget()
                        .help("Toggle notebook")
                }
                Button {
                    session.showMetadata.toggle()
                } label: {
                    Label("Metadata", systemImage: "slider.horizontal.3")
                }
                .touchTarget()
                .help("Toggle metadata drawer")
                Button {
                    session.showNotebook = false
                    session.showAIReading = false
                    session.showMetadata = false
                    toggleFocus()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                        Text("Full Reader")
                    }
                }
                .buttonStyle(.borderedProminent)
                .touchTarget()
                .help("Show only the reader while preserving markup tools")
                // On iPadOS Close Reader moves to a bottom bar, leaving this row more room.
                #if os(macOS)
                Divider().frame(height: 18)
                Button(action: close) {
                    Label("Close Reader", systemImage: "xmark.circle.fill")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.bordered)
                .help("Close reader and return to the library")
                #endif
                }
            }
                }
                .labelStyle(.iconOnly)
                Divider()
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            if book.format == .pdf {
                GeometryReader { geometry in
                    HStack(spacing: 0) {
                        PDFKitReader(session: session)
                            .overlay {
                                if session.isDownloading {
                                    ProgressView("Downloading from the cloud…")
                                        .padding(20)
                                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                                }
                            }
                            .safeAreaInset(edge: .bottom, spacing: 0) {
                                SelectionMarkupBar(session: session)
                            }
                            .task { await session.observeSelection() }
                            .task { await session.observeScale() }
                            .task { await session.observePage() }
                            .background {
                                Group {
                                    Button(action: { session.zoomIn() }) { EmptyView() }
                                        .keyboardShortcut("=", modifiers: .command)
                                    Button(action: { session.zoomIn() }) { EmptyView() }
                                        .keyboardShortcut("+", modifiers: .command)
                                    Button(action: { session.zoomOut() }) { EmptyView() }
                                        .keyboardShortcut("-", modifiers: .command)
                                    Button(action: { session.zoomToFit() }) { EmptyView() }
                                        .keyboardShortcut("0", modifiers: .command)
                                }
                                .opacity(0)
                                .allowsHitTesting(false)
                            }
                        if session.showNotebook {
                            Divider()
                            VStack(alignment: .leading, spacing: 14) {
                                HStack {
                                    Text("Your notebook").font(.system(.title2, design: .serif))
                                    Spacer()
                                    Button("Close", systemImage: "xmark") {
                                        session.showNotebook = false
                                    }
                                    .labelStyle(.iconOnly)
                                }
                                Text("Notes are attached to the current page. Highlights and notes are saved in your library’s PDF copy.")
                                    .font(.caption).foregroundStyle(.secondary)
                                TextEditor(text: $session.note).frame(height: 90)
                                    .border(.secondary.opacity(0.25))
                                    .accessibilityLabel("New page note")
                                Button("Add page note") {
                                    if session.addNote(session.note.trimmingCharacters(in: .whitespacesAndNewlines)) { session.note = "" }
                                }
                                .disabled(session.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || session.view.document == nil)
                                Divider()
                                if session.entries.isEmpty {
                                    Text("Your ideas belong here. Select text to highlight, or write your first note.")
                                        .foregroundStyle(.secondary)
                                }
                                ScrollView {
                                    LazyVStack(alignment: .leading, spacing: 16) {
                                        ForEach(session.entries) { entry in
                                            Button { session.go(to: entry.page) } label: {
                                                VStack(alignment: .leading, spacing: 6) {
                                                    Label("Page \(entry.page + 1)", systemImage: entry.symbol)
                                                        .font(.caption).foregroundStyle(.secondary)
                                                    Text(entry.text).multilineTextAlignment(.leading)
                                                    if !entry.comment.isEmpty { Text(entry.comment).font(.callout).foregroundStyle(.secondary) }
                                                    if !entry.tags.isEmpty { Text(entry.tags).font(.caption).foregroundStyle(.teal) }
                                                }
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .padding(12)
                                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                                            }
                                            .buttonStyle(.plain)
                                            .contextMenu {
                                                Button("Edit comment, tags & color") { editingAnnotation = entry }
                                                Button("Delete annotation", role: .destructive) { session.delete(entry) }
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(20)
                            .frame(width: 260)
                        }
                        if session.showAIReading && geometry.size.width >= 760 {
                            Divider()
                            AIReadingPanel(session: session, title: book.title)
                                .frame(width: 330)
                        }
                        if session.showMetadata {
                            Divider()
                            if let currentBook = library.books.first(where: { $0.id == book.id }) {
                                EditMetadataView(
                                    book: currentBook,
                                    compact: true,
                                    close: { session.showMetadata = false }
                                )
                                .frame(width: 400)
                            }
                        }
                    }
                    .sheet(isPresented: Binding(get: { session.showAIReading && geometry.size.width < 760 }, set: { session.showAIReading = $0 })) {
                        AIReadingPanel(session: session, title: book.title)
                            .frame(minWidth: 360, minHeight: 560)
                    }
                }
            } else if book.format == .epub || book.format == .kepub {
                HStack(spacing: 0) {
                    EPUBReaderView(
                        book: book,
                        session: session.epub,
                        showNotebook: session.showNotebook,
                        closeNotebook: { session.showNotebook = false },
                        showChrome: !isFocused || readerChromeVisible
                    )
                    if session.showMetadata {
                        Divider()
                        if let currentBook = library.books.first(where: { $0.id == book.id }) {
                            EditMetadataView(
                                book: currentBook,
                                compact: true,
                                close: { session.showMetadata = false }
                            )
                            .frame(width: 400)
                        }
                    }
                }
            } else {
                VStack(spacing: 16) {
                    Image(systemName: "book.closed").font(.largeTitle)
                    Text("\(book.format.rawValue) reader not yet available").font(.title2)
                    Text("Your file is safely cataloged. Share it to a compatible reading app. Conversion and protected Kindle books are not supported by this reader.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
                    ShareLink(item: URL(fileURLWithPath: book.filePath)) { Label("Share file", systemImage: "square.and.arrow.up") }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if os(iOS)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isFocused || readerChromeVisible {
                HStack {
                    Spacer()
                    Button(action: isFocused ? toggleFocus : close) {
                        Label(isFocused ? "Exit Full Reader" : "Close Reader",
                              systemImage: isFocused ? "arrow.down.right.and.arrow.up.left" : "xmark.circle.fill")
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    Spacer()
                }
                .padding(.vertical, 8)
                .background(.bar)
            }
        }
        #endif
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { revealReaderChrome() })
        .animation(.easeInOut(duration: 0.2), value: readerChromeVisible)
        .task(id: "\(isFocused)-\(chromeActivity)") {
            guard isFocused else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation { readerChromeVisible = false }
        }
        .onChange(of: isFocused) { _, focused in
            readerChromeVisible = true
            if focused { chromeActivity += 1 }
        }
        .sheet(item: $editingAnnotation) { AnnotationEditor(session: session, entry: $0) }
        .task { if book.format == .pdf { await session.open(book, libraryDirectory: library.directory) } }
        .onChange(of: paper) { session.refreshPaper() }
        .alert("PDF reader", isPresented: Binding(get: { session.errorMessage != nil }, set: { if !$0 { session.errorMessage = nil } })) {
            Button("OK") { session.errorMessage = nil }
        } message: { Text(session.errorMessage ?? "") }
    }

    private func revealReaderChrome() {
        guard isFocused else { return }
        readerChromeVisible = true
        chromeActivity += 1
    }
}

/// Shows "page / total" and opens a small field for jumping to a page.
/// The reader's toolbar. A narrow iPad pane cannot fit every control, and a row that does not
/// fit would widen the whole reader past its pane, so there the row scrolls sideways instead.
private struct ReaderToolbarRow<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        #if os(iOS)
        ViewThatFits(in: .horizontal) {
            content.padding(10)
            ScrollView(.horizontal, showsIndicators: false) {
                content.padding(10)
            }
        }
        #else
        content.padding(10)
        #endif
    }
}

private struct ReaderPageControl: View {
    @Bindable var session: PDFReaderSession
    @State private var showing = false
    @State private var text = ""
    @State private var notFound = false

    var body: some View {
        Button {
            text = ""
            notFound = false
            showing = true
        } label: {
            Text(session.pageCount > 0 ? "\(session.pageNumber) / \(session.pageCount)" : "Page")
                .font(.caption.monospacedDigit())
                .frame(minWidth: 52)
        }
        .disabled(session.pageCount == 0)
        .keyboardShortcut("g", modifiers: [.command, .option])
        .help("Go to page (⌥⌘G)")
        .accessibilityLabel("Go to page")
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Go to page").font(.headline)
                TextField("Page 1–\(session.pageCount)", text: $text)
                    .textFieldStyle(.roundedBorder)
                    #if os(iOS)
                    .keyboardType(.numbersAndPunctuation)
                    #endif
                    .frame(width: 180)
                    .onSubmit(go)
                if notFound {
                    Text("That page isn’t in this PDF.").font(.caption).foregroundStyle(.red)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { showing = false }
                    Button("Go", action: go)
                        .buttonStyle(.borderedProminent)
                        .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(16)
        }
    }

    private func go() {
        if session.goToPage(text) { showing = false } else { notFound = true }
    }
}

private struct ReaderZoomControl: View {
    @Bindable var session: PDFReaderSession

    var body: some View {
        HStack(spacing: 2) {
            Button {
                session.zoomOut()
            } label: {
                Label("Zoom out", systemImage: "minus.magnifyingglass")
            }
            .disabled(!session.canZoomOut)
            .help("Zoom out (⌘-)")

            Menu {
                Button {
                    session.zoomToFit()
                } label: {
                    HStack {
                        Text("Fit to window")
                        if session.isAutoScaled {
                            Image(systemName: "checkmark")
                        }
                    }
                }

                Button {
                    session.zoomToActualSize()
                } label: {
                    HStack {
                        Text("Actual size (100%)")
                        if !session.isAutoScaled && abs(session.currentScale - 1.0) < 0.01 {
                            Image(systemName: "checkmark")
                        }
                    }
                }

                Divider()

                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 4.0], id: \.self) { scale in
                    let pct = Int(scale * 100)
                    Button {
                        session.zoomTo(scale: scale)
                    } label: {
                        HStack {
                            Text("\(pct)%")
                            if !session.isAutoScaled && abs(session.currentScale - scale) < 0.01 {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Text(session.zoomDescription)
                    .font(.caption.monospacedDigit())
                    .frame(minWidth: 55)
            }
            #if os(macOS)
            .menuStyle(.borderlessButton)
            #endif
            .fixedSize()
            .help("Zoom presets")

            Button {
                session.zoomIn()
            } label: {
                Label("Zoom in", systemImage: "plus.magnifyingglass")
            }
            .disabled(!session.canZoomIn)
            .help("Zoom in (⌘+)")
        }
    }
}

struct PDFKitReader: View {
    let session: PDFReaderSession

    var body: some View { HostedPlatformView(view: session.view) }
}

private struct CompactNotebook: View {
    @Bindable var session: PDFReaderSession
    @Environment(\.dismiss) private var dismiss
    @State private var editingAnnotation: ReaderEntry?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Notebook").font(.title2)
                Spacer()
                Button("Done") { dismiss() }
            }
            TextEditor(text: $session.note).frame(height: 100)
                .accessibilityLabel("New page note")
            Button("Add page note") {
                if session.addNote(session.note.trimmingCharacters(in: .whitespacesAndNewlines)) { session.note = "" }
            }
            .disabled(session.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || session.view.document == nil)
            List(session.entries) { entry in
                Button {
                    session.go(to: entry.page)
                    dismiss()
                } label: {
                    VStack(alignment: .leading) {
                        Text("Page \(entry.page + 1)").font(.caption)
                        Text(entry.text)
                    }
                }.buttonStyle(.plain)
                .contextMenu {
                    Button("Edit comment, tags & color") { editingAnnotation = entry }
                    Button("Delete annotation", role: .destructive) { session.delete(entry) }
                }
            }
            if let error = session.errorMessage { Text(error).foregroundStyle(.red) }
        }
        .padding()
        .sheet(item: $editingAnnotation) { AnnotationEditor(session: session, entry: $0) }
    }
}

#if os(macOS)
@MainActor
final class MarkupPDFView: PDFView {
    weak var readerSession: PDFReaderSession?
    private var eventMonitor: Any?
    private var selectingText = false
    private var selectionDragged = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        selectingText = false
        guard window != nil else { return }
        // PDFKit's internal document view receives mouse events, so observe the
        // completed gesture instead of overriding PDFView.mouseUp.
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return event }
                if event.type == .keyDown { return self.turnPage(for: event) ? nil : event }
                self.trackSelectionGesture(event)
                return event
            }
        }
    }

    isolated deinit {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
    }

    /// Left and right arrow keys turn pages while this view has keyboard focus. Up and down
    /// keep scrolling as usual. Returns true when the key was used.
    private func turnPage(for event: NSEvent) -> Bool {
        guard event.window === window,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              let responder = window?.firstResponder as? NSView,
              responder === self || responder.isDescendant(of: self) else { return false }
        switch event.keyCode {
        case 124 where canGoToNextPage:
            goToNextPage(nil)
            return true
        case 123 where canGoToPreviousPage:
            goToPreviousPage(nil)
            return true
        default:
            return false
        }
    }

    override func magnify(with event: NSEvent) {
        if autoScales {
            autoScales = false
        }
        let target = scaleFactor * (1.0 + event.magnification)
        scaleFactor = min(max(target, minScaleFactor), maxScaleFactor)
        readerSession?.updateScaleState()
    }

    override func smartMagnify(with event: NSEvent) {
        if autoScales {
            autoScales = false
            scaleFactor = 1.0
        } else {
            autoScales = true
        }
        readerSession?.updateScaleState()
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            if autoScales { autoScales = false }
            let delta = event.scrollingDeltaY * 0.01
            let target = scaleFactor * (1.0 + delta)
            scaleFactor = min(max(target, minScaleFactor), maxScaleFactor)
            readerSession?.updateScaleState()
            return
        }
        super.scrollWheel(with: event)
    }

    private func trackSelectionGesture(_ event: NSEvent) {
        guard event.window === window else { return }
        switch event.type {
        case .leftMouseDown:
            let point = convert(event.locationInWindow, from: nil)
            let hit = hitTest(point)
            selectingText = bounds.contains(point) && hit != nil && !(hit is NSScroller)
            selectionDragged = event.clickCount > 1 || event.modifierFlags.contains(.shift)
        case .leftMouseDragged:
            if selectingText { selectionDragged = true }
        case .leftMouseUp:
            let shouldApply = selectingText && selectionDragged
            selectingText = false
            selectionDragged = false
            guard shouldApply else { return }
            // Run after PDFKit handles mouse-up and finalizes the selection.
            Task { @MainActor [weak self] in
                self?.readerSession?.finishMarkupSelection()
            }
        default: break
        }
    }

    private static let colors: [(String, NSColor)] = [
        ("Yellow", .systemYellow), ("Green", .systemGreen),
        ("Blue", .systemBlue), ("Pink", .systemPink), ("Purple", .systemPurple)
    ]
    private static let styles: [(String, PDFAnnotationSubtype)] = [
        ("Highlight", .highlight), ("Underline", .underline), ("Strikethrough", .strikeOut)
    ]

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        appendMarkupItems(to: menu)
        appendZoomItems(to: menu)
        return menu
    }

    func appendMarkupItems(to menu: NSMenu) {
        guard let text = currentSelection?.string,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        menu.addItem(.separator())
        for (styleIndex, style) in Self.styles.enumerated() {
            let item = NSMenuItem(title: style.0, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: style.0)
            for (colorIndex, color) in Self.colors.enumerated() {
                let choice = NSMenuItem(title: color.0, action: #selector(markSelection(_:)), keyEquivalent: "")
                choice.target = self
                choice.tag = styleIndex * Self.colors.count + colorIndex
                submenu.addItem(choice)
            }
            item.submenu = submenu
            menu.addItem(item)
        }
    }

    func appendZoomItems(to menu: NSMenu) {
        menu.addItem(.separator())
        let zoomInItem = NSMenuItem(title: "Zoom In", action: #selector(contextZoomIn), keyEquivalent: "")
        zoomInItem.target = self
        menu.addItem(zoomInItem)
        let zoomOutItem = NSMenuItem(title: "Zoom Out", action: #selector(contextZoomOut), keyEquivalent: "")
        zoomOutItem.target = self
        menu.addItem(zoomOutItem)
        let fitItem = NSMenuItem(title: "Fit to Window", action: #selector(contextZoomToFit), keyEquivalent: "")
        fitItem.target = self
        menu.addItem(fitItem)
        let actualItem = NSMenuItem(title: "Actual Size (100%)", action: #selector(contextZoomActualSize), keyEquivalent: "")
        actualItem.target = self
        menu.addItem(actualItem)
    }

    @objc private func contextZoomIn() { readerSession?.zoomIn() }
    @objc private func contextZoomOut() { readerSession?.zoomOut() }
    @objc private func contextZoomToFit() { readerSession?.zoomToFit() }
    @objc private func contextZoomActualSize() { readerSession?.zoomToActualSize() }

    @objc private func markSelection(_ sender: NSMenuItem) {
        let styleIndex = sender.tag / Self.colors.count
        let colorIndex = sender.tag % Self.colors.count
        guard Self.styles.indices.contains(styleIndex), Self.colors.indices.contains(colorIndex) else { return }
        readerSession?.applyMarkup(Self.styles[styleIndex].1, color: Self.colors[colorIndex].1)
    }
}
#else
@MainActor
final class MarkupPDFView: PDFView {
    weak var readerSession: PDFReaderSession?

    private static let colors: [(String, UIColor)] = [
        ("Yellow", .systemYellow), ("Green", .systemGreen),
        ("Blue", .systemBlue), ("Pink", .systemPink), ("Purple", .systemPurple)
    ]
    private static let styles: [(String, PDFAnnotationSubtype)] = [
        ("Highlight", .highlight), ("Underline", .underline), ("Strikethrough", .strikeOut)
    ]

    /// Adds markup choices to the text-selection edit menu. Pinch zoom is built in, and the
    /// session already follows scale and selection changes through PDFView notifications.
    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .context, let readerSession,
              let text = currentSelection?.string,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var items: [UIMenuElement] = []
        // The active tool applies itself shortly after a selection settles; these items are for
        // marking with a different style or color.
        items += Self.styles.map { style in
            UIMenu(title: style.0, children: Self.colors.map { color in
                UIAction(title: color.0) { [weak readerSession] _ in
                    readerSession?.applyMarkup(style.1, color: color.1)
                }
            })
        }
        builder.insertChild(UIMenu(title: "Markup", options: .displayInline, children: items), atEndOfMenu: .root)
    }
}
#endif


private struct SelectionMarkupBar: View {
    @Bindable var session: PDFReaderSession

    private static func activeToolHint(_ tool: ReaderMarkupTool) -> String {
        #if os(macOS)
        "\(tool.rawValue) active — drag over text to mark it. Choose Select to stop."
        #else
        "\(tool.rawValue) active — select text and it is marked automatically. Choose Select to stop."
        #endif
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Picker("Markup tool", selection: $session.markupTool) {
                    ForEach(ReaderMarkupTool.allCases) { tool in
                        Text(tool.rawValue).tag(tool)
                    }
                }
                .pickerStyle(.menu)
                ColorPicker("Color", selection: $session.markupColor, supportsOpacity: false)
                    .fixedSize()
            }
            Text(session.markupTool == .select
                 ? "Select text normally, or choose a markup tool."
                 : Self.activeToolHint(session.markupTool))
                .font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }
}

private struct AnnotationEditor: View {
    let session: PDFReaderSession
    let entry: ReaderEntry
    @Environment(\.dismiss) private var dismiss
    @State private var comment: String
    @State private var tags: String
    @State private var color: Color

    init(session: PDFReaderSession, entry: ReaderEntry) {
        self.session = session
        self.entry = entry
        _comment = State(initialValue: entry.comment)
        _tags = State(initialValue: entry.tags)
        _color = State(initialValue: Color(platformColor: entry.annotation.color.withAlphaComponent(1)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Annotation").font(.title2)
            Text(entry.text).lineLimit(5)
            TextEditor(text: $comment).frame(height: 130).accessibilityLabel("Comment")
            TextField("Tags, separated by commas", text: $tags)
            ColorPicker("Color", selection: $color, supportsOpacity: false)
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Save") {
                    session.errorMessage = nil
                    session.edit(entry, comment: comment, tags: tags, color: PlatformColor(color))
                    if session.errorMessage == nil { dismiss() }
                }.buttonStyle(.borderedProminent)
            }
            if let error = session.errorMessage { Text(error).foregroundStyle(.red) }
        }.padding(20).frame(width: 420)
    }
}
