import SwiftUI
import WebKit
import Observation

struct EPUBChapter: Identifiable, Sendable {
    let id: String
    let title: String
    let fileURL: URL
    let readAccessURL: URL
    let searchableText: String
}

struct EPUBSearchResult: Identifiable {
    let id = UUID()
    let chapterIndex: Int
    let chapterTitle: String
    let snippet: String
}

enum EPUBTheme: String, CaseIterable, Identifiable {
    case light = "Light"
    case sepia = "Sepia"
    case dark = "Dark"

    var id: Self { self }

    var background: String {
        switch self {
        case .light: "#ffffff"
        case .sepia: "#f4ecd8"
        case .dark: "#1c1c1e"
        }
    }

    var foreground: String {
        switch self {
        case .light: "#202124"
        case .sepia: "#433422"
        case .dark: "#e8e8ed"
        }
    }
}

enum EPUBLoadError: LocalizedError {
    case invalidPackage
    case noReadableChapters

    var errorDescription: String? {
        switch self {
        case .invalidPackage: "This EPUB does not contain a readable package manifest."
        case .noReadableChapters: "No readable chapters were found in this EPUB."
        }
    }
}

struct EPUBAnnotation: Identifiable, Codable, Hashable {
    let id: UUID
    let chapterID: String
    let chapterTitle: String
    let quote: String
    var note: String
    let created: Date
    /// "highlight" or "underline"; annotations saved before underlining existed have none.
    var style: String? = nil
}

/// What selecting text does in the EPUB reader.
enum EPUBMarkupTool: String, CaseIterable, Identifiable {
    case off = "Select", highlight = "Highlight", underline = "Underline"
    var id: Self { self }
    /// The style name shared with the page script and saved annotations.
    var style: String? { self == .off ? nil : rawValue.lowercased() }
    var systemImage: String {
        switch self {
        case .off: "text.cursor"
        case .highlight: "highlighter"
        case .underline: "underline"
        }
    }
}

struct EPUBArchiveLoader {
    nonisolated static func load(url: URL, bookID: UUID) throws -> [EPUBChapter] {
        let archive = try MetadataZIP(url: url)
        let root = try extractedRoot(bookID: bookID)
        try extractResources(from: archive, to: root)
        let container = try XMLTreeElement.parse(archive.read("META-INF/container.xml"))
        guard let packagePath = container.all("rootfile").compactMap({ $0["full-path"] }).first else {
            throw EPUBLoadError.invalidPackage
        }
        let package = try XMLTreeElement.parse(archive.read(packagePath))
        var manifest: [String: String] = [:]
        for item in package.all("manifest").flatMap({ $0.children("item") }) {
            guard let id = item["id"], let href = item["href"] else { continue }
            manifest[id] = href
        }
        let spine = package.all("spine").flatMap { $0.children("itemref") }.compactMap { $0["idref"] }
        let packageBase = URL(fileURLWithPath: "/" + packagePath).deletingLastPathComponent()
        var chapters: [EPUBChapter] = []
        for id in spine {
            guard let href = manifest[id] else { continue }
            let decodedHref = href.removingPercentEncoding ?? href
            let archivePath = packageBase.appendingPathComponent(decodedHref).standardized.path.dropFirst()
            guard let data = try? archive.read(String(archivePath)) else { continue }
            let title = chapterTitle(from: data) ?? "Chapter \(chapters.count + 1)"
            chapters.append(EPUBChapter(
                id: String(archivePath),
                title: title,
                fileURL: root.appendingPathComponent(String(archivePath)),
                readAccessURL: root,
                searchableText: searchableText(from: data)
            ))
        }
        guard !chapters.isEmpty else { throw EPUBLoadError.noReadableChapters }
        return chapters
    }

    nonisolated private static func extractedRoot(bookID: UUID) throws -> URL {
        let cache = try FileManager.default.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let root = cache
            .appendingPathComponent("BrantlyEPUB", isDirectory: true)
            .appendingPathComponent(bookID.uuidString, isDirectory: true)
        if FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    nonisolated private static func extractResources(from archive: MetadataZIP, to root: URL) throws {
        for name in try archive.entryNames() {
            guard !name.hasSuffix("/"), let relative = safeRelativePath(name) else { continue }
            guard let data = try? archive.read(name) else { continue }
            let destination = root.appendingPathComponent(relative)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: destination, options: .atomic)
        }
    }

    nonisolated static func safeRelativePath(_ path: String) -> String? {
        let decoded = path.removingPercentEncoding ?? path
        guard !decoded.hasPrefix("/"), !decoded.hasPrefix("\\") else { return nil }
        let components = decoded.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty,
              components.allSatisfy({ $0 != "." && $0 != ".." && !$0.contains("\\") }) else { return nil }
        return components.joined(separator: "/")
    }

    nonisolated private static func chapterTitle(from data: Data) -> String? {
        guard let document = try? XMLTreeElement.parse(data) else { return nil }
        for name in ["h1", "h2", "title"] {
            let value = document.all(name).first?.stringValue
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let value, !value.isEmpty { return value }
        }
        return nil
    }

    nonisolated private static func searchableText(from data: Data) -> String {
        guard let document = try? XMLTreeElement.parse(data) else {
            return String(decoding: data, as: UTF8.self)
        }
        return document.stringValue
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MainActor @Observable
final class EPUBReaderSession: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    var chapters: [EPUBChapter] = []
    var chapterIndex = 0
    var fontSize = 19
    var theme = EPUBTheme.light
    var searchText = ""
    var searchResults: [EPUBSearchResult] = []
    var noteText = ""
    var annotations: [EPUBAnnotation] = []
    var errorMessage: String?
    /// A passing problem, such as nothing being selected to highlight. Unlike `errorMessage`,
    /// it never replaces the book.
    var noticeMessage: String?
    var isLoading = false
    /// While a tool is active, text is marked automatically as soon as it is selected.
    var markupTool = EPUBMarkupTool.off {
        didSet { applyMarkupTool() }
    }

    #if os(iOS)
    /// iPadOS shows the book as swipeable pages; macOS keeps one scrolling column per chapter.
    let isPaged = true
    #else
    let isPaged = false
    #endif

    private var pendingGoToEnd = false
    private var bookID: UUID?
    private var loadedPath: String?
    private var pendingScrollY = 0.0
    private var pendingSearch: String?
    private var backHistory: [Int] = []
    private var forwardHistory: [Int] = []

    var progress: Double {
        guard !chapters.isEmpty else { return 0 }
        return Double(chapterIndex + 1) / Double(chapters.count)
    }

    var progressDescription: String { "\(Int((progress * 100).rounded()))%" }
    var canGoBack: Bool { !backHistory.isEmpty }
    var canGoForward: Bool { !forwardHistory.isEmpty }

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let pageHandler = EPUBPageMessageHandler()
        configuration.userContentController.add(pageHandler, name: "epubPage")
        configuration.userContentController.add(pageHandler, name: "epubAnnotate")
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        pageHandler.session = self
        webView.navigationDelegate = self
    }

    /// Called from the page script when a swipe or edge tap goes past the first or last page.
    fileprivate func turnChapter(forward: Bool) {
        if forward {
            nextChapter()
        } else if chapterIndex > 0 {
            pendingGoToEnd = true
            previousChapter()
        }
    }

    func load(_ book: Book) async {
        guard loadedPath != book.filePath else { return }
        loadedPath = book.filePath
        bookID = book.id
        loadAnnotations()
        isLoading = true
        errorMessage = nil
        do {
            let url = URL(fileURLWithPath: book.filePath)
            let id = book.id
            try await CloudFile.ensureLocal(url)
            chapters = try await Task.detached { try EPUBArchiveLoader.load(url: url, bookID: id) }.value
            chapterIndex = min(max(UserDefaults.standard.integer(forKey: chapterKey), 0), chapters.count - 1)
            pendingScrollY = UserDefaults.standard.double(forKey: scrollKey)
            showCurrentChapter()
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    func previousChapter() {
        guard chapterIndex > 0 else { return }
        selectChapter(chapterIndex - 1)
    }

    func nextChapter() {
        guard chapterIndex + 1 < chapters.count else { return }
        selectChapter(chapterIndex + 1)
    }

    func selectChapter(_ index: Int, recordingHistory: Bool = true) {
        guard chapters.indices.contains(index), index != chapterIndex else { return }
        savePosition { [weak self] in
            guard let self else { return }
            if recordingHistory {
                self.backHistory.append(self.chapterIndex)
                self.forwardHistory.removeAll()
            }
            self.chapterIndex = index
            self.pendingScrollY = 0
            self.showCurrentChapter()
        }
    }

    func goBack() {
        guard let destination = backHistory.popLast() else { return }
        forwardHistory.append(chapterIndex)
        selectChapter(destination, recordingHistory: false)
    }

    func goForward() {
        guard let destination = forwardHistory.popLast() else { return }
        backHistory.append(chapterIndex)
        selectChapter(destination, recordingHistory: false)
    }

    func changeFont(by amount: Int) {
        fontSize = min(max(fontSize + amount, 12), 36)
        applyAppearance()
    }

    func setTheme(_ newTheme: EPUBTheme) {
        theme = newTheme
        applyAppearance()
    }

    func findNext() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        let configuration = WKFindConfiguration()
        configuration.wraps = true
        Task { _ = try? await webView.find(query, configuration: configuration) }
    }

    func searchBook() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            searchResults = []
            return
        }
        searchResults = chapters.enumerated().compactMap { index, chapter in
            guard let range = chapter.searchableText.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else {
                return nil
            }
            let start = chapter.searchableText.index(range.lowerBound, offsetBy: -55, limitedBy: chapter.searchableText.startIndex) ?? chapter.searchableText.startIndex
            let end = chapter.searchableText.index(range.upperBound, offsetBy: 90, limitedBy: chapter.searchableText.endIndex) ?? chapter.searchableText.endIndex
            var snippet = String(chapter.searchableText[start..<end])
            if start != chapter.searchableText.startIndex { snippet = "…" + snippet }
            if end != chapter.searchableText.endIndex { snippet += "…" }
            return EPUBSearchResult(chapterIndex: index, chapterTitle: chapter.title, snippet: snippet)
        }
    }

    func openSearchResult(_ result: EPUBSearchResult) {
        pendingSearch = searchText
        if result.chapterIndex == chapterIndex {
            findNext()
        } else {
            selectChapter(result.chapterIndex)
        }
    }

    /// Marks the current selection with the active tool, or highlights when none is active.
    func highlightSelection() async {
        let style = markupTool.style ?? "highlight"
        let script = """
        (() => {
          const selection = window.getSelection();
          const text = selection ? selection.toString().trim() : '';
          if (!text || selection.rangeCount === 0) return '';
          if (!window.__bpWrapRange(selection.getRangeAt(0), '\(style)')) return '';
          selection.removeAllRanges();
          return text;
        })()
        """
        guard let quote = try? await webView.evaluateJavaScript(script) as? String, !quote.isEmpty else {
            noticeMessage = "Select some text in the book first, then choose Mark."
            return
        }
        recordMarkup(quote: quote, style: style)
    }

    /// Saves text the page script has already marked.
    fileprivate func recordMarkup(quote: String, style: String) {
        guard chapters.indices.contains(chapterIndex) else { return }
        let chapter = chapters[chapterIndex]
        annotations.append(EPUBAnnotation(
            id: UUID(),
            chapterID: chapter.id,
            chapterTitle: chapter.title,
            quote: quote,
            note: "",
            created: Date(),
            style: style
        ))
        persistAnnotations()
    }

    private func applyMarkupTool() {
        webView.evaluateJavaScript("window.__bpTool = '\(markupTool.style ?? "")';")
    }

    /// Defines marking helpers on each page and watches for finished selections, which are
    /// marked automatically while a tool is active. Wrapping each text node lets a mark span
    /// paragraphs and styled runs.
    private static let markupSupportScript = """
    (() => {
      if (window.__bpWrapRange) return;
      const css = style => style === 'underline'
        ? 'background:transparent;color:inherit;text-decoration:underline;text-decoration-color:#2f7de1;text-decoration-thickness:2px;text-underline-offset:3px;'
        : 'background-color:#ffd84d;color:inherit;';
      window.__bpTool = '';
      window.__bpCSS = css;
      window.__bpWrapRange = (range, style) => {
        let nodes = [];
        const root = range.commonAncestorContainer;
        if (root.nodeType === 3) { nodes = [root]; }
        else {
          const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
          while (walker.nextNode()) {
            const node = walker.currentNode;
            if (range.intersectsNode(node) && node.nodeValue.trim()) nodes.push(node);
          }
        }
        let wrapped = false;
        nodes.forEach(node => {
          const start = node === range.startContainer ? range.startOffset : 0;
          const end = node === range.endContainer ? range.endOffset : node.nodeValue.length;
          if (start >= end) return;
          const part = document.createRange();
          part.setStart(node, start); part.setEnd(node, end);
          const mark = document.createElement('mark');
          mark.setAttribute('style', css(style));
          try { part.surroundContents(mark); wrapped = true; } catch (_) {}
        });
        return wrapped;
      };
      let timer = null, pointerDown = false;
      const apply = () => {
        if (!window.__bpTool || pointerDown) return;
        const selection = window.getSelection();
        const text = selection ? selection.toString().trim() : '';
        if (!text || selection.rangeCount === 0) return;
        const style = window.__bpTool;
        if (window.__bpWrapRange(selection.getRangeAt(0), style)) {
          selection.removeAllRanges();
          window.webkit.messageHandlers.epubAnnotate.postMessage({ text: text, style: style });
        }
      };
      const schedule = () => { clearTimeout(timer); timer = setTimeout(apply, 700); };
      document.addEventListener('selectionchange', schedule);
      document.addEventListener('mousedown', () => { pointerDown = true; });
      document.addEventListener('mouseup', () => { pointerDown = false; schedule(); });
    })();
    """

    func addChapterNote() {
        let note = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty, chapters.indices.contains(chapterIndex) else { return }
        let chapter = chapters[chapterIndex]
        annotations.append(EPUBAnnotation(
            id: UUID(),
            chapterID: chapter.id,
            chapterTitle: chapter.title,
            quote: "",
            note: note,
            created: Date()
        ))
        noteText = ""
        persistAnnotations()
    }

    func deleteAnnotation(_ annotation: EPUBAnnotation) {
        annotations.removeAll { $0.id == annotation.id }
        persistAnnotations()
        showCurrentChapter()
    }

    func go(to annotation: EPUBAnnotation) {
        guard let index = chapters.firstIndex(where: { $0.id == annotation.chapterID }) else { return }
        selectChapter(index)
    }

    func savePosition(completion: (() -> Void)? = nil) {
        guard bookID != nil else { completion?(); return }
        let positionScript = isPaged
            ? "(() => { const e = document.scrollingElement || document.documentElement; return e.scrollLeft / Math.max(1, e.scrollWidth); })()"
            : "window.scrollY"
        webView.evaluateJavaScript(positionScript) { [weak self] result, _ in
            Task { @MainActor in
                guard let self else { return }
                let scroll = (result as? NSNumber)?.doubleValue ?? 0
                UserDefaults.standard.set(self.chapterIndex, forKey: self.chapterKey)
                UserDefaults.standard.set(scroll, forKey: self.scrollKey)
                completion?()
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript(Self.markupSupportScript)
        applyMarkupTool()
        applyAppearance()
        applySavedHighlights()
        let scroll = pendingScrollY
        pendingScrollY = 0
        if isPaged {
            if pendingGoToEnd {
                pendingGoToEnd = false
                webView.evaluateJavaScript("window.__bpGoto('end')")
            } else if scroll > 0 {
                webView.evaluateJavaScript("window.__bpGoto(\(scroll))")
            }
        } else if pendingGoToEnd {
            pendingGoToEnd = false
            webView.evaluateJavaScript("window.scrollTo(0, document.documentElement.scrollHeight)")
        } else if scroll > 0 {
            webView.evaluateJavaScript("window.scrollTo(0, \(scroll))")
        }
        #if os(macOS)
        // Give the page keyboard focus so the arrow keys turn pages, unless a field is being edited.
        if let window = webView.window, !(window.firstResponder is NSText) { window.makeFirstResponder(webView) }
        #endif
        if let query = pendingSearch {
            pendingSearch = nil
            let configuration = WKFindConfiguration()
            configuration.wraps = true
            Task { _ = try? await webView.find(query, configuration: configuration) }
        }
    }

    private func showCurrentChapter() {
        guard chapters.indices.contains(chapterIndex) else { return }
        let chapter = chapters[chapterIndex]
        webView.loadFileURL(chapter.fileURL, allowingReadAccessTo: chapter.readAccessURL)
    }

    private func applyAppearance() {
        var script = """
        document.documentElement.style.background='\(theme.background)';
        document.body.style.background='\(theme.background)';
        document.body.style.color='\(theme.foreground)';
        document.body.style.fontSize='\(fontSize)px';
        document.body.style.lineHeight='1.65';
        document.body.style.boxSizing='border-box';
        Array.from(document.querySelectorAll('img,svg')).forEach(e => e.style.maxWidth='100%');
        """
        script += isPaged ? Self.pagedLayoutScript : """
        document.body.style.maxWidth='760px';
        document.body.style.margin='0 auto';
        document.body.style.padding='48px 56px 96px';
        """ + Self.scrolledNavigationScript
        webView.evaluateJavaScript(script)
    }

    /// Lets the scrolling layout move between chapters like pages: scrolling past the end or the
    /// start continues into the next or previous chapter, and the arrow keys turn pages.
    private static let scrolledNavigationScript = """
    (() => {
      if (window.__bpScrollInstalled) return;
      window.__bpScrollInstalled = true;
      const post = message => window.webkit.messageHandlers.epubPage.postMessage(message);
      const el = () => document.scrollingElement || document.documentElement;
      const atBottom = () => el().scrollTop + window.innerHeight >= el().scrollHeight - 2;
      const atTop = () => el().scrollTop <= 0;
      let lastWheel = 0, startedAtEdge = false, accumulated = 0, cooldownUntil = 0;
      // A scroll gesture must begin at the edge, so momentum from scrolling down the chapter
      // never carries on into the next one.
      window.addEventListener('wheel', event => {
        const now = Date.now();
        if (now < cooldownUntil || event.deltaY === 0) return;
        const forward = event.deltaY > 0;
        if (now - lastWheel > 150) {
          accumulated = 0;
          startedAtEdge = forward ? atBottom() : atTop();
        }
        lastWheel = now;
        if (!startedAtEdge) return;
        if (forward ? !atBottom() : !atTop()) { accumulated = 0; return; }
        accumulated += Math.abs(event.deltaY);
        if (accumulated > 90) {
          cooldownUntil = now + 1000;
          accumulated = 0;
          post(forward ? 'next' : 'previous');
        }
      }, { passive: true });
      window.addEventListener('keydown', event => {
        if (event.metaKey || event.ctrlKey || event.altKey) return;
        if (event.target && /input|textarea|select/i.test(event.target.tagName)) return;
        const now = Date.now();
        const goTo = direction => {
          event.preventDefault();
          if (event.repeat || now < cooldownUntil) return;
          cooldownUntil = now + 600;
          post(direction > 0 ? 'next' : 'previous');
        };
        const scrollPage = direction => {
          event.preventDefault();
          el().scrollBy({ top: direction * window.innerHeight * 0.9, behavior: 'smooth' });
        };
        switch (event.key) {
          case 'ArrowRight': (atBottom() ? goTo(1) : scrollPage(1)); break;
          case 'ArrowLeft': (atTop() ? goTo(-1) : scrollPage(-1)); break;
          case 'ArrowDown': case 'PageDown': if (atBottom()) goTo(1); break;
          case 'ArrowUp': case 'PageUp': if (atTop()) goTo(-1); break;
          case ' ': if (!event.shiftKey && atBottom()) goTo(1); else if (event.shiftKey && atTop()) goTo(-1); break;
        }
      });
    })();
    """

    /// Lays the chapter out as full-width columns, one per page, and turns pages by swiping or
    /// tapping the left and right edges. Going past either end asks the app for the adjacent chapter.
    private static let pagedLayoutScript = """
    (() => {
      const el = document.scrollingElement || document.documentElement;
      const width = () => window.innerWidth;
      const pageCount = () => Math.max(1, Math.round(el.scrollWidth / width()));
      const fraction = el.scrollWidth > 0 ? el.scrollLeft / el.scrollWidth : 0;
      document.documentElement.style.cssText += ';height:100%;overflow:hidden;';
      const body = document.body.style;
      body.margin = '0';
      body.maxWidth = 'none';
      body.height = '100vh';
      body.padding = '36px 40px';
      body.columnWidth = 'calc(100vw - 80px)';
      body.columnGap = '80px';
      body.columnFill = 'auto';
      window.__bpGoto = target => {
        requestAnimationFrame(() => requestAnimationFrame(() => {
          const last = pageCount() - 1;
          const page = target === 'end' ? last : Math.min(last, Math.round(target * pageCount()));
          el.scrollTo({ left: page * width() });
        }));
      };
      window.__bpGoto(fraction);
      if (window.__bpInstalled) return;
      window.__bpInstalled = true;
      const turn = direction => {
        const page = Math.round(el.scrollLeft / width()) + direction;
        if (page < 0) { window.webkit.messageHandlers.epubPage.postMessage('previous'); return; }
        if (page >= pageCount()) { window.webkit.messageHandlers.epubPage.postMessage('next'); return; }
        el.scrollTo({ left: page * width(), behavior: 'smooth' });
      };
      const hasSelection = () => (window.getSelection().toString() || '').length > 0;
      // A hardware keyboard turns pages too.
      document.addEventListener('keydown', event => {
        if (event.metaKey || event.ctrlKey || event.altKey) return;
        if (event.target && /input|textarea|select/i.test(event.target.tagName)) return;
        const forward = ['ArrowRight', 'PageDown'].includes(event.key) || (event.key === ' ' && !event.shiftKey);
        const backward = ['ArrowLeft', 'PageUp'].includes(event.key) || (event.key === ' ' && event.shiftKey);
        if (forward || backward) { event.preventDefault(); turn(forward ? 1 : -1); }
      });
      let start = null;
      document.addEventListener('touchstart', event => {
        const touch = event.changedTouches[0];
        start = { x: touch.clientX, y: touch.clientY, selecting: hasSelection() };
      }, { passive: true });
      document.addEventListener('touchend', event => {
        if (!start || start.selecting || hasSelection()) { start = null; return; }
        const touch = event.changedTouches[0];
        const dx = touch.clientX - start.x, dy = touch.clientY - start.y;
        start = null;
        if (Math.abs(dx) > 50 && Math.abs(dx) > Math.abs(dy) * 1.5) { turn(dx < 0 ? 1 : -1); return; }
        if (Math.abs(dx) < 10 && Math.abs(dy) < 10) {
          if (touch.clientX < width() * 0.2) turn(-1);
          else if (touch.clientX > width() * 0.8) turn(1);
        }
      }, { passive: true });
    })();
    """

    private func applySavedHighlights() {
        guard chapters.indices.contains(chapterIndex) else { return }
        struct SavedMark: Encodable { let quote: String; let style: String }
        let quotes = annotations
            .filter { $0.chapterID == chapters[chapterIndex].id && !$0.quote.isEmpty }
            .map { SavedMark(quote: $0.quote, style: $0.style ?? "highlight") }
        guard !quotes.isEmpty,
              let data = try? JSONEncoder().encode(quotes),
              let json = String(data: data, encoding: .utf8) else { return }
        let script = """
        (() => {
          const quotes = \(json);
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          const nodes = []; while (walker.nextNode()) nodes.push(walker.currentNode);
          quotes.forEach(item => {
            for (const node of nodes) {
              if (!node.parentElement || node.parentElement.tagName === 'MARK') continue;
              const index = node.nodeValue.indexOf(item.quote);
              if (index < 0) continue;
              const range = document.createRange();
              range.setStart(node, index); range.setEnd(node, index + item.quote.length);
              const mark = document.createElement('mark');
              mark.setAttribute('style', window.__bpCSS(item.style));
              try { range.surroundContents(mark); } catch (_) {}
              break;
            }
          });
        })()
        """
        webView.evaluateJavaScript(script)
    }

    private func loadAnnotations() {
        guard let data = UserDefaults.standard.data(forKey: annotationsKey),
              let saved = try? JSONDecoder().decode([EPUBAnnotation].self, from: data) else {
            annotations = []
            return
        }
        annotations = saved
    }

    private func persistAnnotations() {
        guard let data = try? JSONEncoder().encode(annotations) else { return }
        UserDefaults.standard.set(data, forKey: annotationsKey)
    }

    private var chapterKey: String { "epub.position.chapter.\(bookID?.uuidString ?? "unknown")" }
    private var scrollKey: String { "epub.position.scroll.\(bookID?.uuidString ?? "unknown")" }
    private var annotationsKey: String { "epub.annotations.\(bookID?.uuidString ?? "unknown")" }
}

struct EPUBReaderView: View {
    let book: Book
    @Bindable var session: EPUBReaderSession
    let showNotebook: Bool
    let closeNotebook: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            EPUBToolbarContainer {
            HStack(spacing: 10) {
                Button("Back", systemImage: "chevron.backward") { session.goBack() }
                    .disabled(!session.canGoBack)
                    .help("Return to the previous reading location")
                Button("Forward", systemImage: "chevron.forward") { session.goForward() }
                    .disabled(!session.canGoForward)
                Button("Previous chapter", systemImage: "chevron.left") { session.previousChapter() }
                    .disabled(session.chapterIndex == 0)
                Menu {
                    ForEach(Array(session.chapters.enumerated()), id: \.element.id) { index, chapter in
                        Button(chapter.title) { session.selectChapter(index) }
                    }
                } label: {
                    Text(session.chapters.indices.contains(session.chapterIndex) ? session.chapters[session.chapterIndex].title : "Contents")
                        .lineLimit(1)
                        .frame(maxWidth: 260, alignment: .leading)
                }
                .disabled(session.chapters.isEmpty)
                Button("Next chapter", systemImage: "chevron.right") { session.nextChapter() }
                    .disabled(session.chapterIndex + 1 >= session.chapters.count)
                Divider().frame(height: 18)
                Button("Smaller text", systemImage: "textformat.size.smaller") { session.changeFont(by: -1) }
                Text("\(session.fontSize) pt").font(.caption.monospacedDigit()).frame(minWidth: 36)
                Button("Larger text", systemImage: "textformat.size.larger") { session.changeFont(by: 1) }
                Menu {
                    ForEach(EPUBTheme.allCases) { theme in
                        Button(theme.rawValue) { session.setTheme(theme) }
                    }
                } label: { Label("Reading theme", systemImage: "circle.lefthalf.filled") }
                if !session.chapters.isEmpty {
                    Slider(
                        value: Binding(
                            get: { Double(session.chapterIndex) },
                            set: { session.selectChapter(Int($0.rounded())) }
                        ),
                        in: 0...Double(max(session.chapters.count - 1, 1)),
                        step: 1
                    )
                    .frame(width: 110)
                    .help("Reading progress")
                    Text(session.progressDescription)
                        .font(.caption.monospacedDigit())
                        .frame(minWidth: 34)
                }
                Spacer()
                TextField("Search book", text: $session.searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                    .onSubmit { session.searchBook() }
                Button("Search book", systemImage: "magnifyingglass") { session.searchBook() }
                    .disabled(session.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if !session.searchResults.isEmpty {
                    Menu {
                        ForEach(session.searchResults) { result in
                            Button {
                                session.openSearchResult(result)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(result.chapterTitle)
                                    Text(result.snippet)
                                }
                            }
                        }
                    } label: {
                        Text("\(session.searchResults.count) results")
                    }
                    .labelStyle(.titleOnly)
                    .fixedSize()
                }
                Menu {
                    Picker("Markup tool", selection: $session.markupTool) {
                        ForEach(EPUBMarkupTool.allCases) { tool in
                            Label(tool.rawValue, systemImage: tool.systemImage).tag(tool)
                        }
                    }
                } label: {
                    Label(session.markupTool == .off ? "Markup" : session.markupTool.rawValue,
                          systemImage: session.markupTool.systemImage)
                }
                .help("Choose Highlight or Underline, then select text to mark it automatically")
                Button("Mark selection", systemImage: "checkmark.circle") {
                    Task { await session.highlightSelection() }
                }
                .help("Mark the selected text with the active tool, or highlight it")
            }
            }
            .labelStyle(.iconOnly)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
            Divider()
            HStack(spacing: 0) {
                ZStack {
                    EPUBWebView(session: session)
                    if session.isLoading { ProgressView("Opening EPUB… Downloading first if it is only in the cloud.") }
                    if let error = session.errorMessage {
                        ContentUnavailableView("EPUB could not be opened", systemImage: "book.closed", description: Text(error))
                    }
                }
                if showNotebook {
                    Divider()
                    EPUBNotebook(session: session, close: closeNotebook)
                        .frame(width: 280)
                }
            }
        }
        .task { await session.load(book) }
        .onDisappear { session.savePosition() }
        .alert("EPUB reader", isPresented: Binding(
            get: { session.noticeMessage != nil },
            set: { if !$0 { session.noticeMessage = nil } }
        )) {
            Button("OK") { session.noticeMessage = nil }
        } message: { Text(session.noticeMessage ?? "") }
    }
}

private struct EPUBNotebook: View {
    @Bindable var session: EPUBReaderSession
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("EPUB notebook").font(.title2)
                Spacer()
                Button("Close", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
            }
            Text("Highlights and notes are saved for this library item.")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $session.noteText)
                .frame(height: 80)
                .border(.secondary.opacity(0.25))
                .accessibilityLabel("New chapter note")
            Button("Add chapter note") { session.addChapterNote() }
                .disabled(session.noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Divider()
            if session.annotations.isEmpty {
                Text("Select text and use the highlighter, or add a note for this chapter.")
                    .foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(session.annotations) { annotation in
                        Button { session.go(to: annotation) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(annotation.chapterTitle).font(.caption).foregroundStyle(.secondary)
                                if !annotation.quote.isEmpty { Text(annotation.quote).lineLimit(4) }
                                if !annotation.note.isEmpty { Text(annotation.note).foregroundStyle(.secondary) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Delete", role: .destructive) { session.deleteAnnotation(annotation) }
                        }
                    }
                }
            }
        }
        .padding(16)
    }
}

private struct EPUBWebView: View {
    let session: EPUBReaderSession

    var body: some View { HostedPlatformView(view: session.webView) }
}

/// Receives page-turn requests from the paged EPUB layout script.
private final class EPUBPageMessageHandler: NSObject, WKScriptMessageHandler {
    weak var session: EPUBReaderSession?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "epubAnnotate" {
            guard let body = message.body as? [String: Any], let text = body["text"] as? String,
                  let style = body["style"] as? String else { return }
            MainActor.assumeIsolated { session?.recordMarkup(quote: text, style: style) }
        } else if let direction = message.body as? String {
            MainActor.assumeIsolated { session?.turnChapter(forward: direction == "next") }
        }
    }
}

/// On iPadOS the long reading toolbar scrolls sideways so every control stays reachable.
private struct EPUBToolbarContainer<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        #if os(iOS)
        ScrollView(.horizontal, showsIndicators: false) { content }
        #else
        content
        #endif
    }
}
