import Foundation

struct OpenLibraryService {
    nonisolated init() {}

    private struct Record: Decodable {
        struct NamedValue: Decodable { let name: String }
        struct Contributor: Decodable { let name: String; let role: String? }
        struct Cover: Decodable { let medium: URL?; let large: URL? }
        let title: String?
        let subtitle: String?
        let authors: [NamedValue]?
        let contributors: [Contributor]?
        let publishers: [NamedValue]?
        let publish_places: [NamedValue]?
        let publish_date: String?
        let cover: Cover?
        let subjects: [NamedValue]?
    }

    private struct GoogleEnvelope: Decodable {
        struct Item: Decodable {
            struct VolumeInfo: Decodable {
                struct ImageLinks: Decodable { let thumbnail: URL? }
                let title: String?
                let subtitle: String?
                let authors: [String]?
                let publisher: String?
                let publishedDate: String?
                let imageLinks: ImageLinks?
                let categories: [String]?
                let description: String?
            }
            let volumeInfo: VolumeInfo
        }
        let items: [Item]?
    }

    private struct EditionRecord: Decodable {
        struct Reference: Decodable { let key: String }
        let title: String?
        let subtitle: String?
        let authors: [Reference]?
        let publishers: [String]?
        let publish_places: [String]?
        let publish_date: String?
        let works: [Reference]?
        let subjects: [String]?
    }

    private struct EditionsEnvelope: Decodable {
        struct Entry: Decodable { let isbn_10: [String]?; let isbn_13: [String]? }
        let entries: [Entry]
    }

    private struct AuthorRecord: Decodable { let name: String? }

    nonisolated func fetchMetadata(isbn: String) async throws -> ExtractedMetadata {
        guard let isbn = BookMetadataService.normalizedISBN(isbn) else { throw MetadataError.invalidISBN }
        var locRecord = try? await LibraryOfCongressService().fetchMetadata(isbn: isbn)
        var usedRelatedLOCRecord = false
        async let edition = try? fetchEdition(isbn: isbn)
        async let openLibrary = try? fetchOpenLibrary(isbn: isbn)
        async let googleBooks = try? fetchGoogleBooks(isbn: isbn)
        let records = await (edition, openLibrary, googleBooks)
        if locRecord?.hasCoreCatalogGaps != false,
           let relatedISBNs = try? await fetchRelatedISBNs(isbn: isbn) {
            for relatedISBN in relatedISBNs where relatedISBN != isbn {
                if let related = try? await LibraryOfCongressService().fetchMetadata(isbn: isbn, recordISBN: relatedISBN) {
                    locRecord = locRecord?.mergingCatalogRecord(related) ?? related
                    usedRelatedLOCRecord = true
                    if locRecord?.hasCoreCatalogGaps == false { break }
                }
            }
        }
        guard var result = locRecord ?? records.0 ?? records.1 ?? records.2 else { throw MetadataError.noMatch }
        if let edition = records.0 { result = result.mergingCatalogRecord(edition) }
        if let legacy = records.1 { result = result.mergingCatalogRecord(legacy) }
        if let google = records.2 { result = result.mergingCatalogRecord(google) }
        if usedRelatedLOCRecord {
            // Related-edition MARC fills shared bibliographic gaps, but the requested ISBN's
            // own record remains authoritative for edition-specific publisher and date.
            result.publicationDate = records.0?.publicationDate ?? records.1?.publicationDate ?? result.publicationDate
            result.publisher = records.0?.publisher ?? records.1?.publisher ?? result.publisher
        }
        return result
    }

    /// ISBNs of every edition of the same work (print, ebook, other years), including this one.
    nonisolated func relatedISBNs(isbn: String) async -> Set<String> {
        guard let isbn = BookMetadataService.normalizedISBN(isbn) else { return [] }
        let related = (try? await fetchRelatedISBNs(isbn: isbn)) ?? []
        // Compare ISBN-10 and ISBN-13 forms alike.
        return Set(([isbn] + related).map(BookGrouping.isbn13))
    }

    nonisolated private func fetchRelatedISBNs(isbn: String) async throws -> [String] {
        guard let editionURL = URL(string: "https://openlibrary.org/isbn/\(isbn).json") else { return [] }
        let edition = try JSONDecoder().decode(EditionRecord.self, from: await fetch(editionURL, limit: 2_000_000))
        guard let workKey = edition.works?.first?.key, workKey.hasPrefix("/works/"),
              let editionsURL = URL(string: "https://openlibrary.org\(workKey)/editions.json?limit=50") else { return [] }
        let envelope = try JSONDecoder().decode(EditionsEnvelope.self, from: await fetch(editionsURL, limit: 4_000_000))
        return envelope.entries.flatMap { ($0.isbn_13 ?? []) + ($0.isbn_10 ?? []) }.compactMap(BookMetadataService.normalizedISBN)
    }

    nonisolated private func fetchEdition(isbn: String) async throws -> ExtractedMetadata {
        guard let url = URL(string: "https://openlibrary.org/isbn/\(isbn).json") else { throw MetadataError.invalidISBN }
        let edition = try JSONDecoder().decode(EditionRecord.self, from: await fetch(url, limit: 2_000_000))
        var names: [String] = []
        for reference in (edition.authors ?? []).prefix(20) {
            guard reference.key.hasPrefix("/authors/"),
                  let authorURL = URL(string: "https://openlibrary.org\(reference.key).json"),
                  let data = try? await fetch(authorURL, limit: 500_000),
                  let name = try? JSONDecoder().decode(AuthorRecord.self, from: data).name,
                  let name = BookMetadataService.clean(name) else { continue }
            names.append(name)
        }
        return ExtractedMetadata(
            title: Self.combinedTitle(edition.title, subtitle: edition.subtitle),
            author: BookMetadataService.clean(ReferenceImporter.normalizedNames(names)),
            publicationDate: BookMetadataService.clean(edition.publish_date),
            publisher: BookMetadataService.clean(edition.publishers?.joined(separator: ", ")),
            isbn: isbn,
            publicationPlace: BookMetadataService.clean(edition.publish_places?.joined(separator: ", ")),
            keywords: edition.subjects,
            suggestedCategory: BookCategorySuggester.suggest(
                subjects: edition.subjects ?? [], title: Self.combinedTitle(edition.title, subtitle: edition.subtitle),
                publisher: edition.publishers?.joined(separator: ", "), isbn: isbn
            )
        )
    }

    /// A catalog work found by title and author, with one of its ISBNs.
    nonisolated struct SearchCandidate: Sendable, Equatable {
        var isbn: String
        var title: String
        var author: String
        var year: Int?
    }

    private struct SearchEnvelope: Decodable {
        struct Document: Decodable {
            let title: String?
            let subtitle: String?
            let author_name: [String]?
            let isbn: [String]?
            let first_publish_year: Int?
        }
        let docs: [Document]
    }

    /// Finds works by title and, when known, author. Used for records with no ISBN.
    nonisolated func search(title: String, author: String?) async throws -> [SearchCandidate] {
        var components = URLComponents(string: "https://openlibrary.org/search.json")
        components?.queryItems = [URLQueryItem(name: "title", value: title)]
            + (author.flatMap { $0.isEmpty ? nil : [URLQueryItem(name: "author", value: $0)] } ?? [])
            + [URLQueryItem(name: "fields", value: "title,subtitle,author_name,isbn,first_publish_year"),
               URLQueryItem(name: "limit", value: "8")]
        guard let url = components?.url else { throw MetadataError.noMatch }
        let envelope = try JSONDecoder().decode(SearchEnvelope.self, from: await fetch(url, limit: 4_000_000))
        return envelope.docs.compactMap { document in
            // Prefer an ISBN-13, which every catalog service accepts.
            let isbns = (document.isbn ?? []).compactMap(BookMetadataService.normalizedISBN)
            guard let isbn = isbns.first(where: { $0.count == 13 }) ?? isbns.first,
                  let title = Self.combinedTitle(document.title, subtitle: document.subtitle) else { return nil }
            return SearchCandidate(
                isbn: isbn, title: title,
                author: ReferenceImporter.normalizedNames(document.author_name ?? []),
                year: document.first_publish_year
            )
        }
    }

    nonisolated static func combinedTitle(_ title: String?, subtitle: String?) -> String? {
        guard let title = BookMetadataService.clean(title) else { return BookMetadataService.clean(subtitle) }
        guard let subtitle = BookMetadataService.clean(subtitle) else { return title }
        let normalizedTitle = title.trimmingCharacters(in: CharacterSet(charactersIn: ": "))
        if normalizedTitle.localizedCaseInsensitiveContains(subtitle) { return title }
        return "\(normalizedTitle): \(subtitle)"
    }

    nonisolated private func fetchOpenLibrary(isbn: String) async throws -> ExtractedMetadata {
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
        let editors = record.contributors?.filter { $0.role?.localizedCaseInsensitiveContains("edit") == true }.map(\.name) ?? []
        var result = ExtractedMetadata(
            title: Self.combinedTitle(record.title, subtitle: record.subtitle),
            author: BookMetadataService.clean(ReferenceImporter.normalizedNames(record.authors?.map(\.name) ?? [])),
            editors: BookMetadataService.clean(ReferenceImporter.normalizedNames(editors)),
            publicationDate: BookMetadataService.clean(record.publish_date),
            publisher: BookMetadataService.clean(record.publishers?.map(\.name).joined(separator: ", ")),
            isbn: isbn,
            publicationPlace: BookMetadataService.clean(record.publish_places?.map(\.name).joined(separator: ", ")),
            keywords: record.subjects?.map(\.name),
            suggestedCategory: BookCategorySuggester.suggest(
                subjects: record.subjects?.map(\.name) ?? [], title: Self.combinedTitle(record.title, subtitle: record.subtitle)
            )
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

    nonisolated private func fetchGoogleBooks(isbn: String) async throws -> ExtractedMetadata {
        var components = URLComponents(string: "https://www.googleapis.com/books/v1/volumes")
        components?.queryItems = [
            URLQueryItem(name: "q", value: "isbn:\(isbn)"),
            URLQueryItem(name: "maxResults", value: "5"),
            URLQueryItem(name: "printType", value: "books")
        ]
        guard let url = components?.url else { throw MetadataError.invalidISBN }
        let data = try await fetch(url, limit: 2_000_000)
        guard let info = try JSONDecoder().decode(GoogleEnvelope.self, from: data).items?.first?.volumeInfo else {
            throw MetadataError.noMatch
        }
        var result = ExtractedMetadata(
            title: Self.combinedTitle(info.title, subtitle: info.subtitle),
            author: BookMetadataService.clean(ReferenceImporter.normalizedNames(info.authors ?? [])),
            publicationDate: BookMetadataService.clean(info.publishedDate),
            publisher: BookMetadataService.clean(info.publisher),
            isbn: isbn,
            summary: BookMetadataService.clean(info.description),
            keywords: info.categories,
            suggestedCategory: BookCategorySuggester.suggest(
                subjects: info.categories ?? [], title: Self.combinedTitle(info.title, subtitle: info.subtitle),
                summary: info.description
            )
        )
        if let coverURL = info.imageLinks?.thumbnail,
           coverURL.host?.hasSuffix("google.com") == true || coverURL.host?.hasSuffix("googleusercontent.com") == true,
           let cover = try? await fetch(coverURL, limit: 5_000_000) {
            result.coverData = await Task.detached(priority: .utility) { BookMetadataService.thumbnail(cover) }.value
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
