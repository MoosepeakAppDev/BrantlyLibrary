import Foundation

struct ArticleStatus: Sendable {
    var retractionNotice: String
    var openAccessPDF: URL?
}

enum ArticleStatusService {
    static func check(doi rawDOI: String, unpaywallEmail: String) async throws -> ArticleStatus {
        guard let doi = CrossrefService.normalizedDOI(rawDOI) else { throw StatusError.invalidDOI }
        async let retraction = crossrefRetraction(doi: doi)
        async let openAccess = unpaywallPDF(doi: doi, email: unpaywallEmail)
        return try await ArticleStatus(retractionNotice: retraction, openAccessPDF: openAccess)
    }

    private static func crossrefRetraction(doi: String) async throws -> String {
        let work = try await crossrefWork(doi: doi)
        let updates = work.updateTo ?? []
        if let notice = updates.first(where: { $0.type.localizedCaseInsensitiveContains("retract") }) {
            return notice.label ?? "Crossref identifies this work as retracted."
        }

        // Some publishers place the relationship on the retraction notice rather than the work.
        var components = URLComponents(string: "https://api.crossref.org/works")
        components?.queryItems = [
            URLQueryItem(name: "filter", value: "relation.retracts:" + doi),
            URLQueryItem(name: "rows", value: "1")
        ]
        guard let url = components?.url else { return "" }
        var request = URLRequest(url: url)
        request.setValue("BrantlyDigitalLibrary/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw StatusError.crossrefUnavailable }
        let result = try JSONDecoder().decode(SearchEnvelope.self, from: data)
        return result.message.items.isEmpty ? "" : "Crossref lists a retraction notice for this work."
    }

    private static func crossrefWork(doi: String) async throws -> CrossrefWork {
        guard let encoded = doi.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let url = URL(string: "https://api.crossref.org/works/" + encoded) else { throw StatusError.invalidDOI }
        var request = URLRequest(url: url)
        request.setValue("BrantlyDigitalLibrary/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw StatusError.crossrefUnavailable }
        return try JSONDecoder().decode(WorkEnvelope.self, from: data).message
    }

    private static func unpaywallPDF(doi: String, email: String) async throws -> URL? {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard email.contains("@") else { throw StatusError.emailRequired }
        guard let encoded = doi.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              var components = URLComponents(string: "https://api.unpaywall.org/v2/" + encoded) else { return nil }
        components.queryItems = [URLQueryItem(name: "email", value: email)]
        guard let url = components.url else { return nil }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw StatusError.unpaywallUnavailable }
        let record = try JSONDecoder().decode(UnpaywallRecord.self, from: data)
        return [record.bestOALocation?.urlForPDF, record.bestOALocation?.url]
            .compactMap { $0.flatMap(URL.init(string:)) }.first
    }

    enum StatusError: LocalizedError {
        case invalidDOI, emailRequired, crossrefUnavailable, unpaywallUnavailable
        var errorDescription: String? {
            switch self {
            case .invalidDOI: "This reference needs a valid DOI."
            case .emailRequired: "Enter an email address for Unpaywall API access."
            case .crossrefUnavailable: "Crossref could not check this work right now."
            case .unpaywallUnavailable: "Unpaywall could not check this work right now."
            }
        }
    }

    private struct WorkEnvelope: Decodable { let message: CrossrefWork }
    private struct SearchEnvelope: Decodable { let message: SearchMessage }
    private struct SearchMessage: Decodable { let items: [CrossrefWork] }
    private struct CrossrefWork: Decodable {
        let updateTo: [Update]?
        enum CodingKeys: String, CodingKey { case updateTo = "update-to" }
    }
    private struct Update: Decodable { let type: String; let label: String? }
    private struct UnpaywallRecord: Decodable {
        let bestOALocation: OALocation?
        enum CodingKeys: String, CodingKey { case bestOALocation = "best_oa_location" }
    }
    private struct OALocation: Decodable {
        let urlForPDF: String?
        let url: String?
        enum CodingKeys: String, CodingKey { case urlForPDF = "url_for_pdf"; case url }
    }
}
