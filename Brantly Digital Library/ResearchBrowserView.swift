import Observation
import SwiftUI
import WebKit

struct ResearchBrowserView: View {
    static let windowID = "research-browser"

    @Environment(LibraryManager.self) private var library
    @Environment(FileImporter.self) private var importer
    @State private var selectedTab = ResearchSite.scholar
    @State private var scholarBrowser = ResearchBrowserModel(site: .scholar)
    @State private var libraryBrowser = ResearchBrowserModel(site: .virginiaTechLibraries)

    var body: some View {
        VStack(spacing: 0) {
            Picker("Research site", selection: $selectedTab) {
                ForEach(ResearchSite.allCases) { site in
                    Label(site.title, systemImage: site.systemImage).tag(site)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 440)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            switch selectedTab {
            case .scholar:
                ResearchBrowserPane(model: scholarBrowser)
            case .virginiaTechLibraries:
                ResearchBrowserPane(model: libraryBrowser)
            }
        }
        .frame(minWidth: 760, minHeight: 560)
        .onChange(of: scholarBrowser.downloadedFileURL) { _, url in
            importDownloadedPDF(url, using: scholarBrowser)
        }
        .onChange(of: libraryBrowser.downloadedFileURL) { _, url in
            importDownloadedPDF(url, using: libraryBrowser)
        }
    }

    private func importDownloadedPDF(_ url: URL?, using model: ResearchBrowserModel) {
        guard let url else { return }
        Task {
            await importer.importBooks(from: [url], into: library)
            model.finishImport()
            try? FileManager.default.removeItem(at: url)
        }
    }
}

private struct ResearchBrowserPane: View {
    @Bindable var model: ResearchBrowserModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button("Back", systemImage: "chevron.left") { model.goBack() }
                    .labelStyle(.iconOnly)
                    .disabled(!model.canGoBack)
                Button("Forward", systemImage: "chevron.right") { model.goForward() }
                    .labelStyle(.iconOnly)
                    .disabled(!model.canGoForward)
                Button(model.isLoading ? "Stop" : "Reload",
                       systemImage: model.isLoading ? "xmark" : "arrow.clockwise") {
                    model.isLoading ? model.stopLoading() : model.reload()
                }
                .labelStyle(.iconOnly)
                Button("Home", systemImage: "house") { model.goHome() }
                    .labelStyle(.iconOnly)

                TextField(model.site.searchPrompt, text: $model.addressText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.submitAddressOrSearch() }

                Button("Go") { model.submitAddressOrSearch() }
                    .buttonStyle(.borderedProminent)

                Button("Open current page in default browser", systemImage: "safari") {
                    model.openExternally()
                }
                .labelStyle(.iconOnly)
                .help("Open in your default browser if a login provider blocks embedded browsers")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()
            ResearchWebView(model: model)
            Divider()

            HStack(spacing: 8) {
                if model.isLoading { ProgressView().controlSize(.small) }
                Image(systemName: model.statusSymbol)
                    .foregroundStyle(model.statusIsError ? .red : .secondary)
                Text(model.statusMessage).lineLimit(1)
                Spacer()
                Text("Sign-in stays in this browser session. PDF links import into your library.")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .font(.caption)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }
}

private struct ResearchWebView: NSViewRepresentable {
    let model: ResearchBrowserModel

    func makeNSView(context: Context) -> WKWebView { model.webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

enum ResearchSite: String, CaseIterable, Identifiable {
    case scholar
    case virginiaTechLibraries

    var id: String { rawValue }
    var title: String { self == .scholar ? "Google Scholar" : "VT Libraries" }
    var systemImage: String { self == .scholar ? "graduationcap" : "building.columns" }
    var homeURL: URL {
        URL(string: self == .scholar ? "https://scholar.google.com" : "https://lib.vt.edu")!
    }
    var searchPrompt: String {
        self == .scholar
            ? "Search Google Scholar or enter a web address"
            : "Enter a web address or use the library search below"
    }
}

@MainActor @Observable
final class ResearchBrowserModel: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    let site: ResearchSite
    @ObservationIgnored let webView: WKWebView
    var addressText = ""
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var isLoading = false
    private(set) var statusMessage = "Ready"
    private(set) var statusIsError = false
    private(set) var downloadedFileURL: URL?
    @ObservationIgnored private var downloadDestinations: [ObjectIdentifier: URL] = [:]

    var statusSymbol: String { statusIsError ? "exclamationmark.triangle" : "checkmark.circle" }

    init(site: ResearchSite) {
        self.site = site
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        goHome()
    }

    func goHome() {
        addressText = site.homeURL.absoluteString
        webView.load(URLRequest(url: site.homeURL))
    }

    func submitAddressOrSearch() {
        let input = addressText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        if let url = normalizedWebURL(from: input) {
            webView.load(URLRequest(url: url))
            return
        }
        guard site == .scholar,
              var components = URLComponents(string: "https://scholar.google.com/scholar") else {
            statusMessage = "Use the VT Libraries page below to search its catalog and databases."
            statusIsError = false
            return
        }
        components.queryItems = [URLQueryItem(name: "q", value: input)]
        if let url = components.url { webView.load(URLRequest(url: url)) }
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func reload() { webView.reload() }
    func stopLoading() { webView.stopLoading() }

    func openExternally() {
        guard let url = webView.url else { return }
        NSWorkspace.shared.open(url)
    }

    func finishImport() {
        statusMessage = "PDF imported into your library."
        statusIsError = false
        downloadedFileURL = nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        statusMessage = "Loading…"
        statusIsError = false
        updateNavigationState()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        statusMessage = "Ready"
        statusIsError = false
        updateNavigationState()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        showNavigationError(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        showNavigationError(error)
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(navigationAction.shouldPerformDownload ? .download : .allow)
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let response = navigationResponse.response
        let isPDF = response.mimeType?.localizedCaseInsensitiveCompare("application/pdf") == .orderedSame ||
            response.suggestedFilename?.lowercased().hasSuffix(".pdf") == true
        decisionHandler(isPDF ? .download : .allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        begin(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        begin(download)
    }

    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let requestURL = navigationAction.request.url {
            webView.load(URLRequest(url: requestURL))
        }
        return nil
    }

    func download(_ download: WKDownload,
                  decideDestinationUsing response: URLResponse,
                  suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        guard response.mimeType?.localizedCaseInsensitiveCompare("application/pdf") == .orderedSame ||
                suggestedFilename.lowercased().hasSuffix(".pdf") else {
            statusMessage = "Only PDF downloads can be imported here."
            statusIsError = true
            completionHandler(nil)
            return
        }
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("pdf")
        downloadDestinations[ObjectIdentifier(download)] = destination
        completionHandler(destination)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let destination = downloadDestinations.removeValue(forKey: ObjectIdentifier(download)) else { return }
        statusMessage = "Importing PDF…"
        statusIsError = false
        downloadedFileURL = destination
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloadDestinations.removeValue(forKey: ObjectIdentifier(download))
        statusMessage = "Download failed: \(error.localizedDescription)"
        statusIsError = true
    }

    private func begin(_ download: WKDownload) {
        download.delegate = self
        statusMessage = "Downloading PDF…"
        statusIsError = false
    }

    private func normalizedWebURL(from input: String) -> URL? {
        if let url = URL(string: input), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
            return url
        }
        guard input.contains("."), !input.contains(" ") else { return nil }
        return URL(string: "https://\(input)")
    }

    private func updateNavigationState() {
        addressText = webView.url?.absoluteString ?? addressText
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }

    private func showNavigationError(_ error: Error) {
        isLoading = false
        statusMessage = "Page failed to load: \(error.localizedDescription)"
        statusIsError = true
        updateNavigationState()
    }
}
