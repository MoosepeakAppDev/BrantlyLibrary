import SwiftUI
import AppKit
import PDFKit
import Observation

enum ReaderPlacement: String, CaseIterable, Identifiable {
    case side = "Beside library"
    case below = "Below library"
    var id: String { rawValue }
}

@MainActor @Observable
final class ReaderWorkspace {
    let browser = LibraryBrowserState()
    var placement: ReaderPlacement = .side
    private(set) var dockedBook: Book?
    private(set) var dockedSession: PDFReaderSession?
    private(set) var focusedBookID: UUID?
    private var sessions: [UUID: PDFReaderSession] = [:]
    private var windows: [UUID: NSWindowController] = [:]

    private func session(for book: Book) -> PDFReaderSession {
        if let existing = sessions[book.id] { return existing }
        let session = PDFReaderSession()
        sessions[book.id] = session
        return session
    }

    func dock(_ book: Book, at placement: ReaderPlacement? = nil) {
        if let placement { self.placement = placement }
        if let controller = windows.removeValue(forKey: book.id) {
            controller.window?.contentView = nil
            controller.close()
        }
        dockedBook = book
        dockedSession = session(for: book)
    }

    func closeDock() {
        focusedBookID = nil
        dockedBook = nil
        dockedSession = nil
    }

    func toggleFocus(_ book: Book) {
        focusedBookID = focusedBookID == book.id ? nil : book.id
    }

    func detach(_ book: Book) {
        if let controller = windows[book.id] {
            controller.showWindow(nil)
            controller.window?.makeKeyAndOrderFront(nil)
            return
        }
        if dockedBook?.id == book.id { closeDock() }
        // Remove the PDF view before handing it to a different SwiftUI host.
        let session = session(for: book)
        session.view.removeFromSuperview()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 740),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = book.title
        window.minSize = NSSize(width: 440, height: 360)
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("Reader-" + book.id.uuidString)
        window.contentView = NSHostingView(rootView: ReaderView(
            book: book, session: session,
            close: { [weak window] in window?.close() },
            dockSide: { [weak self] in self?.dock(book, at: .side) },
            dockBelow: { [weak self] in self?.dock(book, at: .below) },
            detach: nil,
            fullScreen: { [weak window] in window?.toggleFullScreen(nil) },
            isFocused: false,
            toggleFocus: { [weak window] in window?.toggleFullScreen(nil) }
        ))
        let controller = NSWindowController(window: window)
        windows[book.id] = controller
        window.center()
        controller.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
    }

    func openReference(_ book: Book, pageLabel: String) -> Bool {
        let session = session(for: book)
        session.load(book)
        guard let document = session.view.document else { return false }
        let label = pageLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let page = (0..<document.pageCount).first(where: {
            (document.page(at: $0)?.label ?? String($0 + 1)) == label
        }) else { return false }
        detach(book)
        session.go(to: page)
        return true
    }

    func closeAll() {
        closeDock()
        for controller in windows.values {
            controller.window?.contentView = nil
            controller.close()
        }
        windows.removeAll()
        sessions.removeAll()
    }
}

struct LibraryWorkspaceView: View {
    @Environment(ReaderWorkspace.self) private var readers
    @Environment(LibraryManager.self) private var library

    var body: some View {
        Group {
            if !library.isAvailable {
                // There is always a way forward when the saved library folder is gone.
                LibraryRecoveryView()
            } else if readers.focusedBookID != nil {
                DockedReaderPanel()
            } else if readers.dockedBook != nil, readers.placement == .below {
                VSplitView {
                    LibraryView().frame(minHeight: 260)
                    DockedReaderPanel().frame(minHeight: 240)
                }
            } else {
                LibraryView()
            }
        }
    }

}

struct DockedReaderPanel: View {
    @Environment(ReaderWorkspace.self) private var readers

    @ViewBuilder
    var body: some View {
        if let book = readers.dockedBook, let session = readers.dockedSession {
            ReaderView(book: book, session: session, close: { readers.closeDock() },
                       dockSide: { readers.dock(book, at: .side) },
                       dockBelow: { readers.dock(book, at: .below) },
                       detach: { readers.detach(book) }, fullScreen: nil,
                       isFocused: readers.focusedBookID == book.id,
                       toggleFocus: { readers.toggleFocus(book) })
                .id(book.id)
        }
    }
}

private struct ReaderWorkspacePreview: View {
    @State private var library: LibraryManager
    @State private var readers: ReaderWorkspace
    @State private var importer = FileImporter()

    init(placement: ReaderPlacement) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ReaderPreview-" + UUID().uuidString)
        let library = LibraryManager(directory: root)
        let source = root.appendingPathComponent("example.pdf")
        let document = PDFDocument()
        document.insert(PDFPage(), at: 0)
        document.write(to: source)
        let book = Book(title: "A quiet place to read", author: "Library preview", format: .pdf, filePath: source.path, fileSize: 0, addedDate: .now)
        try? library.addBook(book)
        let readers = ReaderWorkspace()
        if let stored = library.books.first {
            readers.browser.selectedID = stored.id
            readers.dock(stored, at: placement)
        }
        _library = State(initialValue: library)
        _readers = State(initialValue: readers)
    }

    var body: some View {
        LibraryWorkspaceView()
            .environment(library)
            .environment(readers)
            .environment(importer)
    }
}

#Preview("Reader beside library") {
    ReaderWorkspacePreview(placement: .side).frame(width: 1500, height: 800)
}

#Preview("Reader below library") {
    ReaderWorkspacePreview(placement: .below).frame(width: 1100, height: 850)
}
