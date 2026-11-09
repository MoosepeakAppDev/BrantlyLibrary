import Foundation

struct LibraryOfCongressService {
    nonisolated func fetchMetadata(isbn: String, recordISBN: String? = nil) async throws -> ExtractedMetadata {
        guard let requestedISBN = BookMetadataService.normalizedISBN(isbn),
              let queryISBN = BookMetadataService.normalizedISBN(recordISBN ?? isbn) else {
            throw MetadataError.invalidISBN
        }
        var components = URLComponents(string: "https://lx2.loc.gov/sru/lcdb")
        components?.queryItems = [
            URLQueryItem(name: "version", value: "1.1"),
            URLQueryItem(name: "operation", value: "searchRetrieve"),
            URLQueryItem(name: "query", value: "bath.isbn=\(queryISBN)"),
            URLQueryItem(name: "maximumRecords", value: "3"),
            URLQueryItem(name: "recordSchema", value: "marcxml")
        ]
        guard let url = components?.url else { throw MetadataError.invalidISBN }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("BrantlyDigitalLibrary/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        guard let metadata = Self.parseMARCXML(data, isbn: requestedISBN) else { throw MetadataError.noMatch }
        return metadata
    }

    nonisolated static func parseMARCXML(_ data: Data, isbn: String) -> ExtractedMetadata? {
        guard let xml = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]),
              let record = try? xml.nodes(forXPath: "//*[local-name()='recordData']/*[local-name()='record']").first,
              let element = record as? XMLElement else { return nil }

        func fields(_ tag: String) -> [XMLElement] {
            ((try? element.nodes(forXPath: "./*[local-name()='datafield' and @tag='\(tag)']")) ?? []).compactMap { $0 as? XMLElement }
        }
        func values(_ field: XMLElement, _ code: String) -> [String] {
            ((try? field.nodes(forXPath: "./*[local-name()='subfield' and @code='\(code)']")) ?? [])
                .compactMap(\.stringValue).compactMap(clean)
        }
        func first(_ tag: String, _ code: String) -> String? {
            fields(tag).compactMap { values($0, code).first }.first
        }
        func names(_ fieldTags: [String], role: String) -> [String] {
            fieldTags.flatMap(fields).compactMap { field in
                let roles = values(field, "e").joined(separator: " ").lowercased()
                let isEditor = roles.contains("editor")
                guard role == "editor" ? isEditor : !isEditor else { return nil }
                return values(field, "a").first.map(cleanName)
            }
        }

        let title = first("245", "a").map(cleanTitlePart)
        let subtitle = first("245", "b").map(cleanTitlePart)
        let statement = first("245", "c")?.lowercased() ?? ""
        var editors = names(["100", "700"], role: "editor")
        var authors = names(["100", "700"], role: "author")
        if editors.isEmpty, statement.contains("edited by"), !authors.isEmpty {
            editors = authors
            authors = []
        }

        let publicationField = fields("264").first { $0.attribute(forName: "ind2")?.stringValue == "1" }
            ?? fields("260").first
        let places = publicationField.map { values($0, "a").map(cleanPlace) } ?? []
        let publisher = publicationField.flatMap { values($0, "b").first }.map(cleanTrailingPunctuation)
        let date = publicationField.flatMap { values($0, "c").first }.flatMap { value in
            value.range(of: #"(?:18|19|20)\d{2}"#, options: .regularExpression).map { String(value[$0]) }
        }
        let edition = first("250", "a").map(cleanTrailingPunctuation)
        let series = first("490", "a").map(cleanTrailingPunctuation)
        let summary = first("520", "a").map(cleanTrailingPunctuation)
        let subjects = fields("650").compactMap { field -> String? in
            let parts = ["a", "x", "y", "z"].flatMap { values(field, $0) }.map(cleanTrailingPunctuation)
            return parts.isEmpty ? nil : parts.joined(separator: " — ")
        }
        let classifications = ["050", "082"].flatMap(fields).compactMap { field -> String? in
            let parts = values(field, "a") + values(field, "b")
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        }
        let fullTitle = OpenLibraryService.combinedTitle(title, subtitle: subtitle)

        return ExtractedMetadata(
            title: fullTitle,
            author: BookMetadataService.clean(ReferenceImporter.normalizedNames(authors)),
            editors: BookMetadataService.clean(ReferenceImporter.normalizedNames(editors)),
            publicationDate: date,
            publisher: publisher,
            isbn: isbn,
            publicationPlace: places.isEmpty ? nil : places.joined(separator: "; "),
            edition: edition,
            series: series,
            summary: summary,
            keywords: subjects,
            classifications: classifications,
            suggestedCategory: BookCategorySuggester.suggest(
                subjects: subjects, classifications: classifications, title: fullTitle, summary: summary,
                publisher: publisher, isbn: isbn, series: series
            )
        )
    }

    nonisolated private static func clean(_ value: String?) -> String? {
        BookMetadataService.clean(value)
    }

    nonisolated private static func cleanName(_ value: String) -> String {
        value.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:/"))
    }

    nonisolated private static func cleanTitlePart(_ value: String) -> String {
        value.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r,.;:/"))
    }

    nonisolated private static func cleanPlace(_ value: String) -> String {
        value.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r,.;:/"))
    }

    nonisolated private static func cleanTrailingPunctuation(_ value: String) -> String {
        value.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r,.;:/"))
    }
}
