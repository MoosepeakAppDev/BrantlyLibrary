import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit

typealias PlatformColor = NSColor
typealias PlatformImage = NSImage
typealias PlatformFont = NSFont
#else
import UIKit

typealias PlatformColor = UIColor
typealias PlatformImage = UIImage
typealias PlatformFont = UIFont
#endif

#if os(macOS)
typealias PlatformView = NSView
#else
typealias PlatformView = UIView
#endif

/// The space between the edge of a pane and its text. iPad panes can meet the screen edge and
/// its rounded corners, so they keep a wider margin.
#if os(macOS)
let paneEdgeInset: CGFloat = 16
#else
let paneEdgeInset: CGFloat = 20
#endif

extension Notification.Name {
    /// Posted on the main thread just before the app quits.
    static var appWillTerminate: Notification.Name {
        #if os(macOS)
        NSApplication.willTerminateNotification
        #else
        UIApplication.willTerminateNotification
        #endif
    }
}

/// Hosts an AppKit or UIKit view that its owner keeps alive across SwiftUI updates,
/// such as a reader session's PDF or web view.
struct HostedPlatformView<Content: PlatformView> {
    let view: Content
}

#if os(macOS)
extension HostedPlatformView: NSViewRepresentable {
    func makeNSView(context: Context) -> Content { view }
    func updateNSView(_ nsView: Content, context: Context) {}
}
#else
extension HostedPlatformView: UIViewRepresentable {
    func makeUIView(context: Context) -> Content { view }
    func updateUIView(_ uiView: Content, context: Context) {}
}
#endif

/// `HSplitView` on macOS. iPadOS has no resizable split container, so the panes sit side by side.
struct HorizontalSplit<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        #if os(macOS)
        HSplitView { content }
        #else
        HStack(spacing: 0) { content }
        #endif
    }
}

extension Color {
    init(platformColor: PlatformColor) {
        #if os(macOS)
        self.init(nsColor: platformColor)
        #else
        self.init(uiColor: platformColor)
        #endif
    }
}

extension Image {
    init(platformImage: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: platformImage)
        #else
        self.init(uiImage: platformImage)
        #endif
    }
}

extension PlatformImage {
    /// The bitmap behind the image, for Vision and ImageIO.
    nonisolated var cgImageRepresentation: CGImage? {
        #if os(macOS)
        cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        cgImage
        #endif
    }

    /// Encoded bytes that ImageIO can read (TIFF on macOS, PNG on iPadOS).
    nonisolated var imageData: Data? {
        #if os(macOS)
        tiffRepresentation
        #else
        pngData()
        #endif
    }
}

extension PlatformColor {
    /// The color's sRGB red, green, and blue components, or nil when it cannot be converted.
    nonisolated var sRGBComponents: (red: CGFloat, green: CGFloat, blue: CGFloat)? {
        #if os(macOS)
        guard let converted = usingColorSpace(.sRGB) else { return nil }
        return (converted.redComponent, converted.greenComponent, converted.blueComponent)
        #else
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        return getRed(&red, green: &green, blue: &blue, alpha: &alpha) ? (red, green, blue) : nil
        #endif
    }
}

extension View {
    /// Makes a small toolbar control comfortable to hit with a finger: at least 44 × 44 points
    /// and a larger icon on iPadOS. macOS keeps its compact pointer-sized controls.
    @ViewBuilder
    func touchTarget() -> some View {
        #if os(iOS)
        self.imageScale(.large)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        #else
        self
        #endif
    }

    /// A checkbox on macOS; iPadOS has no checkbox style, so it keeps the standard switch.
    @ViewBuilder
    func checkboxToggleStyle() -> some View {
        #if os(macOS)
        toggleStyle(.checkbox)
        #else
        self
        #endif
    }

    /// A link-styled button on macOS; iPadOS has no link style, so it uses a borderless button.
    @ViewBuilder
    func linkButtonStyle() -> some View {
        #if os(macOS)
        buttonStyle(.link)
        #else
        buttonStyle(.borderless)
        #endif
    }
}

extension PlatformFont {
    /// The same font with the italic trait, or the font itself when no italic face exists.
    var italicVariant: PlatformFont {
        #if os(macOS)
        NSFontManager.shared.convert(self, toHaveTrait: .italicFontMask)
        #else
        fontDescriptor.withSymbolicTraits(.traitItalic).map { UIFont(descriptor: $0, size: pointSize) } ?? self
        #endif
    }
}

// MARK: - Clipboard

enum Clipboard {
    /// Replaces the clipboard contents with plain text and, when given, an RTF representation.
    static func copy(_ text: String, rtf: Data? = nil) {
        #if os(macOS)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if let rtf { pasteboard.setData(rtf, forType: .rtf) }
        pasteboard.setString(text, forType: .string)
        #else
        var item: [String: Any] = [UTType.utf8PlainText.identifier: text]
        if let rtf { item[UTType.rtf.identifier] = rtf }
        UIPasteboard.general.items = [item]
        #endif
    }
}

// MARK: - Opening URLs

enum PlatformWorkspace {
    /// Opens a URL in the system's default handler, such as the default browser.
    static func open(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }
}

// MARK: - Security-scoped bookmarks

/// Persistent access to user-chosen folders. macOS needs an explicit security scope;
/// on iPadOS, bookmarks of document-picker URLs carry their scope implicitly.
enum SecurityScopedBookmark {
    nonisolated static func data(for url: URL) throws -> Data {
        #if os(macOS)
        try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
    }

    nonisolated static func resolve(_ data: Data, isStale: inout Bool) throws -> URL {
        #if os(macOS)
        try URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &isStale)
        #else
        try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale)
        #endif
    }
}

// MARK: - Saving and choosing files

@MainActor
enum FileSaver {
    /// Asks where to save `data`. macOS shows a Save panel; iPadOS shows the Files export picker.
    static func save(_ data: Data, suggestedName: String, contentType: UTType, title: String? = nil,
                     message: String? = nil, onError: @escaping (Error) -> Void) {
        #if os(macOS)
        let panel = NSSavePanel()
        if let title { panel.title = title }
        if let message { panel.message = message }
        panel.allowedContentTypes = [contentType]
        panel.nameFieldStringValue = suggestedName
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try data.write(to: url, options: .atomic) }
            catch { onError(error) }
        }
        #else
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(suggestedName)
            try data.write(to: file, options: .atomic)
            let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
            PresentationAnchor.present(picker)
        } catch {
            onError(error)
        }
        #endif
    }
}

@MainActor
enum FolderPicker {
    /// Asks for a folder. On macOS the Open panel can also create one; `prompt` and `message`
    /// are macOS-only because the iPadOS document picker has no equivalent text.
    static func chooseFolder(prompt: String, message: String) async -> URL? {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = prompt
        panel.message = message
        return panel.runModal() == .OK ? panel.url : nil
        #else
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.allowsMultipleSelection = false
        let delegate = FolderPickerDelegate()
        picker.delegate = delegate
        return await withCheckedContinuation { continuation in
            delegate.continuation = continuation
            activeDelegate = delegate
            PresentationAnchor.present(picker)
        }
        #endif
    }

    #if os(iOS)
    /// Keeps the picker's delegate alive until the user picks or cancels.
    fileprivate static var activeDelegate: FolderPickerDelegate?
    #endif
}

#if os(iOS)
private final class FolderPickerDelegate: NSObject, UIDocumentPickerDelegate {
    var continuation: CheckedContinuation<URL?, Never>?

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        finish(urls.first)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finish(nil)
    }

    private func finish(_ url: URL?) {
        continuation?.resume(returning: url)
        continuation = nil
        FolderPicker.activeDelegate = nil
    }
}

/// Presents UIKit controllers from code that has no view of its own, such as exporters.
@MainActor
enum PresentationAnchor {
    static func present(_ controller: UIViewController) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var top = scene?.keyWindow?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        top?.present(controller, animated: true)
    }
}
#endif
