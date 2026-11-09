// Quick Cite returns to and pastes into the frontmost writing app through the
// Accessibility API, which only exists on macOS.
#if os(macOS)
import SwiftUI
import Observation
import ApplicationServices

@MainActor @Observable
final class WritingApplicationTracker: NSObject {
    private(set) var lastApplication: NSRunningApplication?
    private let workspace = NSWorkspace.shared

    override init() {
        super.init()
        workspace.notificationCenter.addObserver(
            self,
            selector: #selector(applicationDidActivate(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
    }

    deinit {
        workspace.notificationCenter.removeObserver(self)
    }

    var applicationName: String? {
        guard let application = lastApplication, !application.isTerminated else { return nil }
        return application.localizedName
    }

    var isMicrosoftWord: Bool {
        lastApplication?.bundleIdentifier == "com.microsoft.Word"
    }

    @discardableResult
    func returnToWritingApplication() -> Bool {
        guard let application = lastApplication, !application.isTerminated else { return false }
        return application.activate(options: [.activateAllWindows])
    }

    @objc private func applicationDidActivate(_ notification: Notification) {
        guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              application.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              application.activationPolicy == .regular else { return }
        lastApplication = application
    }
}

enum CitationInsertion {
    static var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    static func requestAccessibilityPermission() -> Bool {
        let options = [
            kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true
        ] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func insertAfterApplicationSwitch(_ text: String, preferDirectInsertion: Bool) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(preferDirectInsertion ? 550 : 400))
            guard AXIsProcessTrusted() else { return }
            if preferDirectInsertion && insertIntoFocusedSelection(text) {
                return
            }
            let source = CGEventSource(stateID: .hidSystemState)
            let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true)
            let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false)
            keyDown?.flags = .maskCommand
            keyUp?.flags = .maskCommand
            keyDown?.post(tap: .cghidEventTap)
            keyUp?.post(tap: .cghidEventTap)
        }
    }

    private static func insertIntoFocusedSelection(_ text: String) -> Bool {
        let systemWideElement = AXUIElementCreateSystemWide()
        var focusedValue: CFTypeRef?
        let copyResult = AXUIElementCopyAttributeValue(
            systemWideElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedValue
        )
        guard copyResult == .success, let focusedValue else { return false }
        let focusedElement = unsafeBitCast(focusedValue, to: AXUIElement.self)
        return AXUIElementSetAttributeValue(
            focusedElement,
            kAXSelectedTextAttribute as CFString,
            text as CFString
        ) == .success
    }
}

/// A small floating window for citing while writing in another app: search, select sources,
/// then copy an in-text citation, a reference list, or LaTeX/Pandoc citation keys.
struct QuickCiteView: View {
    static let windowID = "quick-cite"

    @Environment(LibraryManager.self) private var library
    @Environment(WritingApplicationTracker.self) private var writingApplication
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("citationStyle") private var style = CitationStyle.apa
    @AppStorage("quickCiteAutomaticPaste") private var automaticPaste = false
    @State private var query = ""
    @State private var selection: Set<UUID> = []
    @State private var page = ""
    @State private var copied: String?
    @State private var accessibilityAllowed = false

    private var matches: [Book] {
        let terms = query.split(separator: " ").map(String.init)
        let found = library.books.filter { book in
            terms.allSatisfy { term in
                [book.title, book.author, book.research.container, book.research.citationKey, CitationFormatter.year(book) ?? ""]
                    .contains { $0.localizedStandardContains(term) }
            }
        }
        return BookSorter.sorted(found, by: .author, ascending: true)
    }

    /// Selected sources in list order, which numbered styles use for numbering.
    private var chosen: [Book] { matches.filter { selection.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search author, title, year, or key", text: $query)
                .textFieldStyle(.roundedBorder)
            List(matches, selection: $selection) { book in
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title).lineLimit(2)
                    Text(CitationFormatter.inText([book], style: style.isNumeric ? .apa : style))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .tag(book.id)
            }
            .frame(minHeight: 180)
            HStack {
                Picker("Style", selection: $style) {
                    ForEach(CitationStyle.allCases) { Text($0.shortName).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                TextField("Page", text: $page)
                    .frame(width: 60)
                    .help("Optional page or range for the in-text citation")
            }
            Toggle("Paste automatically after returning", isOn: $automaticPaste)
                .onChange(of: automaticPaste) { _, enabled in
                    if enabled && !accessibilityAllowed {
                        accessibilityAllowed = CitationInsertion.requestAccessibilityPermission()
                    }
                }
            if automaticPaste {
                HStack(alignment: .firstTextBaseline) {
                    Text(automaticPasteHelp)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !accessibilityAllowed {
                        Spacer()
                        Button("Request Access") {
                            accessibilityAllowed = CitationInsertion.requestAccessibilityPermission()
                        }
                        .controlSize(.small)
                    }
                }
            }
            if !chosen.isEmpty {
                Text(CitationFormatter.inText(chosen, style: style, page: page))
                    .font(.callout).textSelection(.enabled)
                    .accessibilityLabel("Preview")
            }
            HStack {
                Button(copyAndReturnTitle) {
                    let text = CitationFormatter.inText(chosen, style: style, page: page)
                    copy(text, label: "In-text citation")
                    attachWordPayload(kind: .citation, text: text)
                    returnAndPasteIfEnabled(alwaysReturn: true)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("c", modifiers: [.command, .shift])
                Button("Copy Only") {
                    copy(CitationFormatter.inText(chosen, style: style, page: page), label: "In-text citation")
                }
                Button(referenceActionTitle) {
                    CitationFormatter.copy(chosen, style: style)
                    copied = chosen.count == 1 ? "Reference copied" : "Reference list copied"
                    attachWordPayload(
                        kind: .bibliography,
                        text: NSPasteboard.general.string(forType: .string) ?? ""
                    )
                    returnAndPasteIfEnabled()
                }
                Menu("Keys") {
                    Button("LaTeX  \\cite{…}") {
                        copyKeys { "\\cite{" + $0.joined(separator: ",") + "}" }
                        returnAndPasteIfEnabled()
                    }
                    Button("Pandoc  [@…]") {
                        copyKeys { "[" + $0.map { "@" + $0 }.joined(separator: "; ") + "]" }
                        returnAndPasteIfEnabled()
                    }
                    Button("Keys only") {
                        copyKeys { $0.joined(separator: ", ") }
                        returnAndPasteIfEnabled()
                    }
                }
                .fixedSize()
            }
            .disabled(chosen.isEmpty)
            Text(copied ?? (style.isNumeric ? "Numbered styles number the selected sources in list order." : "Select one or more sources. ⇧⌘C copies the citation."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(minWidth: 320, idealWidth: 360, minHeight: 380)
        .onChange(of: selection) { _, _ in copied = nil }
        .onAppear { refreshAccessibilityPermission() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                refreshAccessibilityPermission()
            }
        }
    }

    private var copyAndReturnTitle: String {
        if let name = writingApplication.applicationName {
            if automaticPaste && accessibilityAllowed {
                return "Insert in \(name)"
            }
            return "Copy & Return to \(name)"
        }
        return "Copy Citation"
    }

    private var automaticPasteHelp: String {
        if accessibilityAllowed {
            if writingApplication.isMicrosoftWord {
                return "Connected to Microsoft Word. Citations will be inserted at Word’s current selection."
            }
            return "The citation will be pasted at the cursor in the app you return to."
        }
        return "Allow Brantly Digital Library in System Settings > Privacy & Security > Accessibility. Citations will still be copied."
    }

    private var referenceActionTitle: String {
        automaticPaste && accessibilityAllowed ? "Insert Reference" : "Copy Reference"
    }

    private func copy(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = label + " copied"
    }

    private func refreshAccessibilityPermission() {
        accessibilityAllowed = CitationInsertion.hasAccessibilityPermission
    }

    private func attachWordPayload(kind: WordCitationPayload.Kind, text: String) {
        guard writingApplication.isMicrosoftWord else { return }
        let locator = page.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = WordCitationPayload(
            kind: kind,
            sourceIDs: chosen.map(\.id),
            style: style.rawValue,
            locator: locator.isEmpty ? nil : locator,
            renderedText: text
        )
        WordCitationExchange.latest = payload
        if let data = payload.encodedData {
            NSPasteboard.general.setData(data, forType: WordCitationPayload.pasteboardType)
        }
    }

    private func returnAndPasteIfEnabled(alwaysReturn: Bool = false) {
        guard alwaysReturn || (automaticPaste && accessibilityAllowed) else { return }
        let returned = writingApplication.returnToWritingApplication()
        if returned,
           automaticPaste,
           accessibilityAllowed,
           let text = NSPasteboard.general.string(forType: .string) {
            CitationInsertion.insertAfterApplicationSwitch(
                text,
                preferDirectInsertion: writingApplication.isMicrosoftWord
            )
        }
    }

    /// Stores keys for any selected sources that lack one, so the copied keys stay valid.
    private func copyKeys(_ format: ([String]) -> String) {
        let keyed = library.assignCitationKeys(chosen)
        copy(format(keyed.map(\.research.citationKey)), label: "Citation keys")
    }
}

struct CiteCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandMenu("Cite") {
            Button("Quick Cite") { openWindow(id: QuickCiteView.windowID) }
                .keyboardShortcut("c", modifiers: [.control, .command])
        }
    }
}
#endif
