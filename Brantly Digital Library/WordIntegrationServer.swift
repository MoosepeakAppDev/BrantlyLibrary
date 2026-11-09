import Foundation
import Network
import Observation

/// Serves Brantly Cite to Microsoft Word.
///
/// - `https://localhost:3000` serves the Word task pane and its API. Word only loads add-ins over
///   HTTPS, so this listener uses the per-Mac certificate from `LocalhostCertificate`.
/// - `http://127.0.0.1:19842` keeps the original bridge for development tools.
///
/// Both listen on the loopback interface only, so other computers cannot reach the library.
@MainActor @Observable
final class WordIntegrationServer {
    static let addInPort: UInt16 = 3000
    static let bridgePort: UInt16 = 19842

    /// Why the task pane cannot be served, if it cannot.
    private(set) var addInError: String?
    private(set) var isServingAddIn = false

    @ObservationIgnored private var listeners: [NWListener] = []
    @ObservationIgnored private weak var library: LibraryManager?
    @ObservationIgnored private let engine = CitationEngine.shared
    @ObservationIgnored private let queue = DispatchQueue(label: "dev.brantly.word-integration")

    func start(library: LibraryManager) {
        self.library = library
        guard listeners.isEmpty else { return }
        startListener(port: Self.bridgePort, parameters: .tcp, isAddIn: false)
        do {
            let identity = try LocalhostCertificate.identity()
            let tls = NWProtocolTLS.Options()
            guard let secIdentity = sec_identity_create(identity) else { throw LocalhostCertificateError.invalidCertificate }
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, secIdentity)
            startListener(port: Self.addInPort, parameters: NWParameters(tls: tls), isAddIn: true)
        } catch {
            addInError = error.localizedDescription
        }
    }

    private func startListener(port: UInt16, parameters: NWParameters, isAddIn: Bool) {
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else { return }
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        do {
            let listener = try NWListener(using: parameters, on: endpointPort)
            // The server lives as long as the app.
            let server = self
            listener.newConnectionHandler = { connection in
                Task { @MainActor in server.accept(connection) }
            }
            listener.stateUpdateHandler = { state in
                Task { @MainActor in server.listener(port: port, isAddIn: isAddIn, changedTo: state) }
            }
            listener.start(queue: queue)
            listeners.append(listener)
        } catch {
            if isAddIn { addInError = error.localizedDescription }
        }
    }

    private func listener(port: UInt16, isAddIn: Bool, changedTo state: NWListener.State) {
        guard isAddIn else { return }
        switch state {
        case .ready:
            isServingAddIn = true
            addInError = nil
        case .failed(let error):
            isServingAddIn = false
            addInError = error == .posix(.EADDRINUSE)
                ? "Port \(port) is in use by another program. Quit the old Brantly Cite server (`npm run uninstall-service` in WordAddIn) and relaunch the app."
                : error.localizedDescription
        default:
            break
        }
    }

    // MARK: HTTP

    private struct Request {
        var method: String
        var path: String
        var query: [String: String]
        var body: Data
    }

    private struct Response {
        var status: Int
        var contentType: String
        var body: Data
        var headers: [String: String] = [:]

        static func json<T: Encodable>(_ value: T, status: Int = 200) -> Response {
            Response(status: status, contentType: "application/json", body: (try? JSONEncoder().encode(value)) ?? Data("{}".utf8))
        }

        static func error(_ message: String, status: Int = 400) -> Response {
            json(ErrorBody(error: message), status: status)
        }
    }

    private struct ErrorBody: Encodable { var error: String }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1_048_576) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self else { return connection.cancel() }
                var accumulated = buffer
                if let data { accumulated.append(data) }
                if let request = Self.parse(accumulated) {
                    let response = await self.respond(to: request)
                    self.send(response, on: connection)
                } else if error == nil && !isComplete && accumulated.count < 8_000_000 {
                    self.receive(on: connection, buffer: accumulated)
                } else {
                    self.send(.error("Incomplete request"), on: connection)
                }
            }
        }
    }

    private static func parse(_ data: Data) -> Request? {
        guard let headerEnd = data.range(of: Data("\r\n\r\n".utf8)),
              let header = String(data: data[..<headerEnd.lowerBound], encoding: .utf8) else { return nil }
        let lines = header.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2 else { return nil }
        let length = lines.lazy
            .filter { $0.lowercased().hasPrefix("content-length:") }
            .compactMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) }
            .first ?? 0
        let bodyStart = headerEnd.upperBound
        guard data.count >= bodyStart + length else { return nil }
        let components = URLComponents(string: "https://localhost" + parts[1])
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        return Request(
            method: String(parts[0]),
            path: components?.percentEncodedPath ?? String(parts[1]),
            query: query,
            body: Data(data[bodyStart..<(bodyStart + length)])
        )
    }

    private func send(_ response: Response, on connection: NWConnection) {
        let reasons = [200: "OK", 302: "Found", 400: "Bad Request", 404: "Not Found", 500: "Internal Server Error"]
        var head = "HTTP/1.1 \(response.status) \(reasons[response.status] ?? "OK")\r\n"
        head += "Content-Type: \(response.contentType)\r\nContent-Length: \(response.body.count)\r\n"
        head += "Cache-Control: no-store\r\nConnection: close\r\n"
        for (name, value) in response.headers { head += "\(name): \(value)\r\n" }
        connection.send(content: Data((head + "\r\n").utf8) + response.body, completion: .contentProcessed { _ in connection.cancel() })
    }

    // MARK: Routes

    private func respond(to request: Request) async -> Response {
        // The task pane calls /api/native/v1/…; development tools call /v1/… directly.
        let path = request.path.hasPrefix("/api/native/") ? String(request.path.dropFirst("/api/native".count)) : request.path
        switch (request.method, path) {
        case ("GET", "/"):
            return Response(status: 302, contentType: "text/plain", body: Data(), headers: ["Location": "/taskpane.html"])
        case ("GET", "/v1/status"):
            return .json(StatusBody(connected: true, libraryItems: library?.books.count ?? 0))
        case ("GET", "/v1/search"):
            return .json(search(request.query["q"] ?? ""))
        case ("GET", "/v1/pending"):
            guard let payload = WordCitationExchange.latest, let tag = payload.contentControlTag else {
                return .error("No citation is waiting to be inserted", status: 404)
            }
            return .json(PendingBody(tag: tag, text: payload.renderedText))
        case ("POST", "/v1/csl/items"):
            guard let input = try? JSONDecoder().decode(SourcesBody.self, from: request.body) else { return .error("Invalid CSL item request") }
            return .json(ItemsBody(items: cslItems(input.sourceIDs)))
        case ("GET", "/api/csl/styles"):
            return await engineResponse { try await .json(StylesBody(styles: self.engine.styles())) }
        case ("POST", "/api/csl/styles/import"):
            guard let input = try? JSONDecoder().decode(ImportBody.self, from: request.body) else { return .error("Choose a CSL style file (.csl).") }
            return await engineResponse { try await .json(self.engine.importStyle(xml: input.xml)) }
        case ("POST", "/api/csl/render-document"):
            return await renderDocument(request.body)
        case ("GET", _) where path.hasPrefix("/api/csl/styles/"):
            let id = String(path.dropFirst("/api/csl/styles/".count)).removingPercentEncoding ?? ""
            return await engineResponse(notFound: true) {
                let info = try await self.engine.styleInfo(id)
                // Build the document's style now so its first citation inserts without a pause.
                let engine = self.engine
                Task.detached(priority: .utility) { try? await engine.warm(styleID: info.id) }
                return .json(info)
            }
        case ("GET", _):
            return staticFile(path)
        default:
            return .error("Not found", status: 404)
        }
    }

    private func engineResponse(notFound: Bool = false, _ operation: () async throws -> Response) async -> Response {
        do {
            return try await operation()
        } catch {
            return .error(error.localizedDescription, status: notFound ? 404 : 400)
        }
    }

    private func renderDocument(_ body: Data) async -> Response {
        guard let input = try? JSONDecoder().decode(RenderBody.self, from: body) else { return .error("Invalid citation request") }
        guard !input.clusters.isEmpty else { return .error("No citations were supplied.") }
        let sourceIDs = Array(Set(input.clusters.flatMap(\.sourceIDs)))
        let items = cslItems(sourceIDs)
        guard items.count == sourceIDs.count else { return .error("One or more Brantly library records are unavailable.") }
        do {
            let itemsJSON = String(decoding: try JSONEncoder().encode(items), as: UTF8.self)
            let clustersJSON = String(decoding: try JSONEncoder().encode(input.clusters), as: UTF8.self)
            let rendered = try await engine.render(styleID: input.style, itemsJSON: itemsJSON, clustersJSON: clustersJSON)
            return Response(status: 200, contentType: "application/json", body: rendered)
        } catch {
            return .error(error.localizedDescription)
        }
    }

    /// Task pane files bundled in BrantlyCite. Only these names are served.
    private func staticFile(_ path: String) -> Response {
        let types = [
            "taskpane.html": "text/html; charset=utf-8",
            "taskpane.js": "text/javascript; charset=utf-8",
            "citation-document.js": "text/javascript; charset=utf-8",
            "taskpane.css": "text/css; charset=utf-8",
            "icon-16.png": "image/png", "icon-32.png": "image/png",
            "icon-64.png": "image/png", "icon-80.png": "image/png"
        ]
        let name = (path as NSString).lastPathComponent
        guard path == "/" + name || path == "/assets/" + name, let type = types[name],
              let url = Self.resource(named: name), let data = try? Data(contentsOf: url) else {
            return .error("Not found", status: 404)
        }
        return Response(status: 200, contentType: type, body: data)
    }

    /// Locates a bundled Brantly Cite file, whether resources are copied flat or in a folder.
    nonisolated static func resource(named name: String) -> URL? {
        let base = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        return [base, base.appendingPathComponent("BrantlyCite")]
            .map { $0.appendingPathComponent(name) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: Library

    private func search(_ query: String) -> SearchBody {
        guard let library else { return SearchBody(items: []) }
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let matches = library.books.filter { book in
            terms.isEmpty || terms.allSatisfy { term in
                [book.title, book.author, CitationFormatter.year(book) ?? "", book.research.citationKey]
                    .contains { $0.localizedStandardContains(term) }
            }
        }
        let items = BookSorter.sorted(matches, by: .author, ascending: true).prefix(50).map { book in
            SearchItem(id: book.id, title: book.title, author: book.author, year: CitationFormatter.year(book))
        }
        return SearchBody(items: Array(items))
    }

    private func cslItems(_ sourceIDs: [UUID]) -> [CSLItem] {
        guard let library else { return [] }
        return sourceIDs.compactMap { id in library.books.first { $0.id == id }.map(CSLItem.init) }
    }

    // MARK: Bodies

    private struct StatusBody: Encodable { var connected: Bool; var libraryItems: Int }
    private struct PendingBody: Encodable { var tag: String; var text: String }
    private struct SearchItem: Encodable { var id: UUID; var title: String; var author: String; var year: String? }
    private struct SearchBody: Encodable { var items: [SearchItem] }
    private struct SourcesBody: Decodable { var sourceIDs: [UUID] }
    private struct ItemsBody: Encodable { var items: [CSLItem] }
    private struct StylesBody: Encodable { var styles: [CitationEngine.StyleInfo] }
    private struct ImportBody: Decodable { var xml: String }

    private struct Cluster: Codable {
        var citationID: String?
        var sourceIDs: [UUID]
        var locator: String?
        var noteIndex: Int?
    }

    private struct RenderBody: Decodable {
        var style: String
        var clusters: [Cluster]
    }
}
