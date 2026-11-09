// The Word add-in is sideloaded into Word for Mac and talks to WordIntegrationServer.
#if os(macOS)
import AppKit
import CryptoKit
import Observation
import SwiftUI

/// Installs Brantly Cite into Microsoft Word: trusts the localhost certificate and places the
/// add-in manifest in Word's add-in folder. Offered on first launch and from the Cite menu.
@MainActor @Observable
final class WordAddInSetup {
    static let windowID = "word-add-in-setup"
    static let wordBundleID = "com.microsoft.Word"
    private static let manifestName = "brantly-cite.xml"
    private static let addInID = "f27bbad7-dc7e-41a8-a974-178fc9d40ccb"
    private static let installedHashKey = "wordAddInInstalledManifest"
    private static let promptedHashKey = "wordAddInPromptedManifest"
    private static let folderBookmarkKey = "wordAddInFolderBookmark"

    private(set) var isCertificateTrusted = false
    private(set) var isManifestCurrent = false
    private(set) var message: String?
    private(set) var isError = false

    var isWordInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.wordBundleID) != nil }
    var isComplete: Bool { isCertificateTrusted && isManifestCurrent }

    /// First launch, or a newer manifest than the one installed, and the user has not
    /// dismissed the prompt for this manifest.
    var shouldPrompt: Bool {
        refresh()
        guard isWordInstalled, !isComplete, let hash = Self.manifestHash else { return false }
        return UserDefaults.standard.string(forKey: Self.promptedHashKey) != hash
    }

    func refresh() {
        isCertificateTrusted = LocalhostCertificate.isTrusted()
        isManifestCurrent = Self.manifestHash != nil && UserDefaults.standard.string(forKey: Self.installedHashKey) == Self.manifestHash
    }

    func notedPrompt() {
        UserDefaults.standard.set(Self.manifestHash, forKey: Self.promptedHashKey)
    }

    // MARK: Certificate

    func trustCertificate() {
        do {
            try LocalhostCertificate.trust()
            refresh()
            report(isCertificateTrusted ? "The certificate is trusted." : "macOS did not mark the certificate as trusted.", error: !isCertificateTrusted)
        } catch {
            report("\(error.localizedDescription) You can trust it manually: choose Open in Keychain Access, double-click “\(LocalhostCertificate.label)”, and set Trust to Always Trust.", error: true)
        }
    }

    func openCertificateInKeychainAccess() {
        do {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Brantly Cite localhost.cer")
            try LocalhostCertificate.certificateData().write(to: url, options: .atomic)
            NSWorkspace.shared.open(url)
        } catch {
            report(error.localizedDescription, error: true)
        }
    }

    // MARK: Manifest

    /// Word for Mac loads sideloaded add-ins from this folder in its container.
    private static var wordAddInFolder: URL {
        let home = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home)
            .appendingPathComponent("Library/Containers/com.microsoft.Word/Data/Documents/wef", isDirectory: true)
    }

    func installManifest() {
        // Outside the sandbox the folder is writable directly (macOS may ask once). In the sandbox,
        // reuse a folder the user chose before, or ask them to choose it.
        if (try? write(to: Self.wordAddInFolder)) != nil { return installed() }
        if let folder = rememberedFolder() {
            let accessed = folder.startAccessingSecurityScopedResource()
            defer { if accessed { folder.stopAccessingSecurityScopedResource() } }
            if (try? write(to: folder)) != nil { return installed() }
        }
        chooseFolderAndInstall()
    }

    private func chooseFolderAndInstall() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = Self.wordAddInFolder.deletingLastPathComponent()
        panel.prompt = "Install Add-in"
        panel.message = "Choose Word’s “wef” folder (or the Documents folder that contains it) so Brantly Cite can add itself to Word."
        guard panel.runModal() == .OK, let chosen = panel.url else { return }
        let accessed = chosen.startAccessingSecurityScopedResource()
        defer { if accessed { chosen.stopAccessingSecurityScopedResource() } }
        do {
            let folder = chosen.lastPathComponent == "wef" ? chosen : chosen.appendingPathComponent("wef", isDirectory: true)
            guard folder.path.contains("/Containers/com.microsoft.Word/") else {
                return report("That folder is not Word’s add-in folder. Choose Library ▸ Containers ▸ Microsoft Word ▸ Data ▸ Documents ▸ wef.", error: true)
            }
            try write(to: folder)
            if let bookmark = try? chosen.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
                UserDefaults.standard.set(bookmark, forKey: Self.folderBookmarkKey)
            }
            installed()
        } catch {
            report("Could not install the add-in: \(error.localizedDescription)", error: true)
        }
    }

    private func rememberedFolder() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: Self.folderBookmarkKey) else { return nil }
        var stale = false
        return try? URL(resolvingBookmarkData: data, options: .withSecurityScope, bookmarkDataIsStale: &stale)
    }

    private func write(to folderOrParent: URL) throws {
        let folder = folderOrParent.lastPathComponent == "wef" ? folderOrParent : folderOrParent.appendingPathComponent("wef", isDirectory: true)
        guard let source = BundledResource.url(named: "manifest.xml") else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Remove copies installed by hand under another name so Word does not list the add-in twice.
        let existing = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in existing where file.pathExtension == "xml" && file.lastPathComponent != Self.manifestName {
            if let text = try? String(contentsOf: file, encoding: .utf8), text.contains(Self.addInID) {
                try? FileManager.default.removeItem(at: file)
            }
        }
        try Data(contentsOf: source).write(to: folder.appendingPathComponent(Self.manifestName), options: .atomic)
    }

    private func installed() {
        UserDefaults.standard.set(Self.manifestHash, forKey: Self.installedHashKey)
        refresh()
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.wordBundleID).isEmpty
        report(running
               ? "Installed. Quit and reopen Word, then choose References ▸ Brantly Cite."
               : "Installed. Open Word and choose References ▸ Brantly Cite.", error: false)
    }

    private static var manifestHash: String? {
        guard let url = BundledResource.url(named: "manifest.xml"), let data = try? Data(contentsOf: url) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func report(_ text: String, error: Bool) {
        message = text
        isError = error
    }
}

struct WordAddInSetupView: View {
    @Environment(WordAddInSetup.self) private var setup
    @Environment(WordIntegrationServer.self) private var server

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Add Brantly Cite to Word")
                    .font(.title2.bold())
                Text("Insert citations, footnotes, and bibliographies from your library directly in Microsoft Word.")
                    .foregroundStyle(.secondary)
            }

            if !setup.isWordInstalled {
                Label("Microsoft Word is not installed on this Mac.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }

            step(
                number: 1,
                title: "Trust the local connection",
                detail: "Word connects to this app at https://localhost. macOS asks for your password to trust this Mac’s certificate; it is valid only for localhost.",
                done: setup.isCertificateTrusted
            ) {
                Button("Trust Certificate…") { setup.trustCertificate() }
                Button("Open in Keychain Access") { setup.openCertificateInKeychainAccess() }
                    .buttonStyle(.link)
            }

            step(
                number: 2,
                title: "Install the add-in",
                detail: "Adds Brantly Cite to Word’s References tab.",
                done: setup.isManifestCurrent
            ) {
                Button("Install in Word…") { setup.installManifest() }
                    .disabled(!setup.isWordInstalled)
            }

            if let error = server.addInError {
                Label(error, systemImage: "bolt.horizontal.circle")
                    .foregroundStyle(.red)
            }

            if let message = setup.message {
                Text(message)
                    .foregroundStyle(setup.isError ? .red : .secondary)
                    .textSelection(.enabled)
            }

            HStack {
                Spacer()
                if setup.isComplete {
                    Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
        }
        .padding(24)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { setup.refresh() }
    }

    private func step<Actions: View>(number: Int, title: String, detail: String, done: Bool, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle")
                .font(.title2)
                .foregroundStyle(done ? .green : .secondary)
                .accessibilityLabel(done ? "Step \(number), done" : "Step \(number)")
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !done {
                    HStack(spacing: 12) { actions() }
                }
            }
        }
    }
}

/// Opens the setup window on first launch, and again when an update changes the add-in.
struct WordAddInSetupPrompt: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    let setup: WordAddInSetup

    func body(content: Content) -> some View {
        content.task {
            guard setup.shouldPrompt else { return }
            setup.notedPrompt()
            openWindow(id: WordAddInSetup.windowID)
        }
    }
}

struct WordAddInCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .appSettings) {
            Button("Set Up Word Add-in…") { openWindow(id: WordAddInSetup.windowID) }
        }
    }
}
#endif
