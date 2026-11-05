import Foundation

struct OpenLibraryService {
    nonisolated init() {}

    private struct Record: Decodable {
        struct NamedValue: Decodable { let name: String }
        struct Cover: Decodable { let medium: URL?; let large: URL? }
        let title: String?
        let authors: [NamedValue]?
        let publishers: [NamedValue]?
        let publish_date: String?
        let cover: Cover?
    }

    nonisolated func fetchMetadata(isbn: String) async throws -> ExtractedMetadata {
        guard let isbn = BookMetadataService.normalizedISBN(isbn) else { throw MetadataError.invalidISBN }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "openlibrary.org"
        components.path = "/api/books"
        components.queryItems = [
            URLQueryItem(name: "bibkeys", value: "ISBN:" + isbn),
            URLQueryItem(name: "jscmd", value: "data"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components.url else { throw MetadataError.invalidISBN }
        let data = try await fetch(url, limit: 2_000_000)
        let records = try JSONDecoder().decode([String: Record].self, from: data)
        guard let record = records["ISBN:" + isbn] else { throw MetadataError.noMatch }
        var result = ExtractedMetadata(
            title: BookMetadataService.clean(record.title),
            author: BookMetadataService.clean(record.authors?.map(\.name).joined(separator: ", ")),
            publicationDate: BookMetadataService.clean(record.publish_date),
            publisher: BookMetadataService.clean(record.publishers?.map(\.name).joined(separator: ", ")),
            isbn: isbn
        )
        if let coverURL = record.cover?.medium ?? record.cover?.large,
           coverURL.scheme == "https", coverURL.host == "covers.openlibrary.org",
           let cover = try? await fetch(coverURL, limit: 5_000_000) {
            result.coverData = await Task.detached(priority: .utility) {
                BookMetadataService.thumbnail(cover)
            }.value
        }
        return result
    }

    nonisolated private func fetch(_ url: URL, limit: Int) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("BrantlyDigitalLibrary/1.0", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
              response.expectedContentLength <= limit else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }
}
