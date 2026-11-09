import AppKit
import UniformTypeIdentifiers

enum RISExporter {
    static func citation(for book: Book) -> String {
        var lines = ["TY  - \(book.research.kind.ris)"]
        func field(_ tag: String, _ value: String?) {
            guard let value else { return }
            // Keep metadata on one line so embedded line breaks cannot create RIS records.
            let clean = value.components(separatedBy: .newlines).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { lines.append("\(tag)  - \(clean)") }
        }
        field("TI", book.title)
        // Semicolons separate authors; commas may be part of "Surname, Given name".
        if book.author.lowercased() != "unknown author" {
            for author in PersonName.parse(book.author) { field("AU", author.inverted) }
        }
        if let published = book.publicationDateText, !published.isEmpty {
            if let range = published.range(of: #"\b[12][0-9]{3}\b"#, options: .regularExpression) {
                field("PY", String(published[range]))
            }
            field("DA", published)
        } else if let date = book.publicationDate {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
            field("PY", String(calendar.component(.year, from: date)))
        }
        let research = book.research
        // Publisher-like fields: RIS uses PB for a thesis university and a report's institution.
        switch research.kind {
        case .thesis:
            field("PB", research.institution.isEmpty ? book.publisher : research.institution)
            field("M3", research.thesisType)
        case .report:
            field("PB", research.institution.isEmpty ? book.publisher : research.institution)
            field("SN", research.reportNumber)
        default:
            field("PB", book.publisher)
        }
        field("CY", book.publicationPlace)
        switch research.kind {
        case .article, .newspaper, .magazine:
            field("T2", research.container)
            field("SN", research.issn)
            field("IS", research.issue)
        case .conference, .preprint, .webpage:
            field("T2", research.container)
        case .chapter:
            field("T2", research.container)
            field("SN", book.isbn)
        case .book:
            field("T2", book.series)
            field("SN", book.isbn)
        case .report:
            field("T2", research.container)
        case .thesis:
            break
        }
        field("DO", research.doi)
        field("UR", research.url)
        field("VL", research.volume)
        field("ET", research.edition)
        let pages = research.pages.replacingOccurrences(of: "–", with: "-").split(separator: "-", maxSplits: 1)
        if let first = pages.first { field("SP", String(first)) }
        if pages.count == 2 { field("EP", String(pages[1])) }
        // A2 is the RIS secondary author: editors of a book or of a chapter's host volume.
        if [.book, .chapter, .conference].contains(research.kind) {
            for editor in PersonName.parse(research.editors) { field("A2", editor.inverted) }
        }
        field("Y2", research.accessed)
        field("AB", book.description)
        for tag in book.tags { field("KW", tag) }
        lines.append("ER  - ")
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    @MainActor
    static func export(_ book: Book, onError: @escaping (String) -> Void) {
        export([book], onError: onError)
    }

    @MainActor
    static func export(_ books: [Book], onError: @escaping (String) -> Void) {
        guard let book = books.first else { return }
        let panel = NSSavePanel()
        panel.title = "Export citations"
        panel.allowedContentTypes = [UTType(filenameExtension: "ris") ?? .plainText]
        let title = book.title.components(separatedBy: CharacterSet(charactersIn: "/:\\"))
            .joined(separator: "-")
        panel.nameFieldStringValue = books.count == 1 ? String(title.prefix(120)) + ".ris" : "Research citations.ris"
        panel.message = "Exports the book’s current metadata. Separate multiple authors with semicolons in Edit metadata."
        let data = Data(books.map { citation(for: $0) }.joined().utf8)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try data.write(to: url, options: .atomic) }
            catch { onError("Could not export citation: \(error.localizedDescription)") }
        }
    }
}
