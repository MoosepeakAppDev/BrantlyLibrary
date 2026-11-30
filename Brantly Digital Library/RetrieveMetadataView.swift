import SwiftUI

/// Fills empty citation fields for many sources from Crossref, PubMed, arXiv or Open Library.
struct RetrieveMetadataView: View {
    @Environment(LibraryManager.self) private var library
    @Environment(\.dismiss) private var dismiss
    let books: [Book]
    /// Looks only for a real title and author, from the file and a title search as well as from
    /// identifiers, for records that still show import placeholders.
    var findsTitleAndAuthor = false
    @State private var outcomes: [UUID: String] = [:]
    @State private var updated: [Book] = []
    @State private var done = 0
    @State private var running = false
    @State private var saved = false
    @State private var task: Task<Void, Never>?
    @State private var doiText: String

    init(books: [Book], findsTitleAndAuthor: Bool = false) {
        self.books = books
        self.findsTitleAndAuthor = findsTitleAndAuthor
        _doiText = State(initialValue: books.count == 1 ? books[0].research.doi : "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if findsTitleAndAuthor {
                Text("Find titles and authors").font(.title2.bold())
                Text("Checks each item’s title and author against the text of its first pages, reading scanned pages with text recognition. Titles and authors that are missing, or that the document doesn’t show — such as a working file name or the account that saved the file — are replaced from the item’s identifiers, catalog matches the document confirms, or the first page itself. Details the document confirms are kept.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Retrieve metadata").font(.title2.bold())
                Text("Uses each source’s DOI, PubMed ID, arXiv ID or ISBN — or one found in its PDF — to fill empty fields. Fields you have already entered are never overwritten.")
                    .foregroundStyle(.secondary)
            }
            if books.count == 1, !findsTitleAndAuthor {
                HStack(spacing: 10) {
                    TextField("DOI, for example 10.1000/xyz123", text: $doiText)
                        .textFieldStyle(.roundedBorder)
                        .disabled(running || done > 0)
                        .onSubmit(start)
                    Button("Look Up DOI", action: start)
                        .buttonStyle(.borderedProminent)
                        .disabled(running || done > 0 || CrossrefService.normalizedDOI(doiText) == nil)
                }
                Text("Paste a DOI or doi.org link to retrieve its citation metadata from Crossref.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: Double(done), total: Double(max(books.count, 1))) {
                Text(running ? "Checking \(done + 1) of \(books.count)…" : "\(done) of \(books.count) checked")
            }
            List(books) { book in
                HStack {
                    Text(book.title).lineLimit(1)
                    Spacer()
                    Text(outcomes[book.id] ?? "Waiting").font(.caption)
                        .foregroundStyle(outcomes[book.id]?.hasPrefix("Updated") == true ? .teal : .secondary)
                }
            }
            .frame(minHeight: 200)
            if let error = library.errorMessage { Text(error).foregroundStyle(.red) }
            HStack {
                Text(saved ? "Saved \(updated.count) updated record\(updated.count == 1 ? "" : "s")." : "").font(.callout)
                Spacer()
                if !running && done == 0 {
                    if findsTitleAndAuthor {
                        Button("Find Titles and Authors", action: start)
                    } else {
                        Button(books.count == 1 ? "Use Saved Identifier or Scan PDF" : "Retrieve Metadata", action: start)
                    }
                }
                if running { Button("Stop") { task?.cancel() } }
                Button(saved || done == books.count ? "Done" : "Cancel") { task?.cancel(); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 620, height: 480)
        .onDisappear { task?.cancel() }
    }

    /// Says which of the title and author were found; other fields may have been filled too.
    private static func titleAndAuthorOutcome(_ original: Book, _ filled: Book) -> String {
        switch (filled.title != original.title, filled.author != original.author) {
        case (true, true): "Updated title and author"
        case (true, false): "Updated title"
        case (false, true): "Updated author"
        case (false, false): "Other details only"
        }
    }

    /// How many of `updated` have been handed to the library.
    @State private var savedCount = 0

    /// Saves records found since the last save, in one catalog write.
    private func saveFound() {
        guard updated.count > savedCount else { return }
        library.updateBooks(Array(updated[savedCount...]))
        library.flushPendingSave()
        savedCount = updated.count
    }

    private func start() {
        guard !running, done == 0 else { return }
        running = true
        task = Task {
            for book in books {
                if Task.isCancelled { break }
                do {
                    let filled: Book
                    if findsTitleAndAuthor {
                        filled = try await MetadataRetrieval.findTitleAndAuthor(for: book)
                    } else if books.count == 1, let doi = CrossrefService.normalizedDOI(doiText), book.id == books[0].id {
                        let online = try await MetadataRetrieval.lookup(.doi(doi))
                        var record = book
                        record.research.doi = doi
                        filled = MetadataRetrieval.fill(record, from: online)
                    } else {
                        filled = try await MetadataRetrieval.retrieve(for: book)
                    }
                    if filled != book {
                        updated.append(filled)
                        outcomes[book.id] = findsTitleAndAuthor ? Self.titleAndAuthorOutcome(book, filled) : "Updated"
                    } else {
                        outcomes[book.id] = "Already complete"
                    }
                } catch {
                    if findsTitleAndAuthor {
                        outcomes[book.id] = "Nothing found"
                    } else {
                        outcomes[book.id] = error.localizedDescription.hasPrefix("No record") ? "No identifier found" : "Lookup failed"
                    }
                }
                done += 1
                // Long runs save as they go, so stopping partway keeps what was found.
                if updated.count - savedCount >= 25 { saveFound() }
            }
            running = false
            saveFound()
            saved = savedCount > 0 && library.errorMessage == nil
        }
    }
}
