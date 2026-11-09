import SwiftUI

/// Adds references from DOIs, ISBNs, PubMed IDs and arXiv IDs, with or without a PDF.
struct AddByIdentifierView: View {
    @Environment(LibraryManager.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var results: [Result] = []
    @State private var looking = false
    @State private var task: Task<Void, Never>?
    @State private var message: String?

    struct Result: Identifiable {
        let id = UUID()
        let identifier: ReferenceIdentifier
        var book: Book?
        var error: String?
        var duplicate = false
        var include = true
    }

    private var detected: [ReferenceIdentifier] { ReferenceIdentifier.detect(in: input) }
    private var addable: [Book] { results.filter { $0.include && !$0.duplicate }.compactMap(\.book) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add by identifier").font(.title2.bold())
            Text("Paste DOIs, ISBNs, PubMed IDs or arXiv IDs, one per line. Links such as doi.org or arxiv.org URLs work too.")
                .foregroundStyle(.secondary)
            TextEditor(text: $input)
                .font(.body.monospaced())
                .frame(height: 110)
                .border(.quaternary)
                .accessibilityLabel("Identifiers")
            HStack {
                Text(detected.isEmpty ? "No identifiers recognized yet" : "Recognized: " + detected.map(\.description).joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                if looking { ProgressView().controlSize(.small) }
                Button("Look Up") { lookUp() }
                    .disabled(detected.isEmpty || looking)
                    .keyboardShortcut(.return, modifiers: .command)
            }
            if !results.isEmpty {
                List($results) { $result in
                    HStack(alignment: .firstTextBaseline) {
                        Toggle("Add", isOn: $result.include)
                            .labelsHidden()
                            .disabled(result.book == nil || result.duplicate)
                        VStack(alignment: .leading, spacing: 2) {
                            if let book = result.book {
                                Text(book.title).font(.headline).lineLimit(2)
                                Text([book.author, book.research.kind.rawValue, CitationFormatter.year(book) ?? ""]
                                    .filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                if result.duplicate {
                                    Text("Already in your library").font(.caption).foregroundStyle(.orange)
                                }
                            } else {
                                Text(result.identifier.description).font(.headline)
                                Text(result.error ?? "Looking up…").font(.caption)
                                    .foregroundStyle(result.error == nil ? Color.secondary : Color.red)
                            }
                        }
                    }
                }
                .frame(minHeight: 160)
            }
            Text("Only the identifier is sent to Crossref, PubMed, arXiv or Open Library. References are added without a file; attach PDFs later from the book details.")
                .font(.caption).foregroundStyle(.secondary)
            if let message { Text(message).font(.callout) }
            if let error = library.errorMessage { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Close") { task?.cancel(); dismiss() }
                Button("Add \(addable.count) Reference\(addable.count == 1 ? "" : "s")") { add() }
                    .buttonStyle(.borderedProminent)
                    .disabled(addable.isEmpty || looking)
            }
        }
        .padding(24)
        .frame(width: 620, height: results.isEmpty ? 400 : 620)
        .onDisappear { task?.cancel() }
    }

    private func lookUp() {
        task?.cancel()
        let identifiers = detected
        let known = Set(library.books.flatMap { ResearchUtilities.identityKeys($0) })
        results = identifiers.map { Result(identifier: $0) }
        message = nil
        looking = true
        task = Task {
            // One request at a time keeps within each service's polite-use limits.
            for (index, identifier) in identifiers.enumerated() {
                if Task.isCancelled { break }
                do {
                    let book = try await MetadataRetrieval.lookup(identifier)
                    guard index < results.count else { break }
                    results[index].book = book
                    results[index].duplicate = ResearchUtilities.identityKeys(book).contains(where: known.contains)
                    results[index].include = !results[index].duplicate
                } catch {
                    guard index < results.count else { break }
                    results[index].error = error.localizedDescription
                    results[index].include = false
                }
            }
            looking = false
        }
    }

    private func add() {
        let books = addable.map { book -> Book in
            var stored = book
            stored.addedDate = Date()
            return stored
        }
        do {
            try library.addBooks(books)
            message = "Added \(books.count) reference\(books.count == 1 ? "" : "s")."
            results.removeAll { $0.include && !$0.duplicate && $0.book != nil }
            input = ""
        } catch {
            library.errorMessage = "Could not add references: \(error.localizedDescription)"
        }
    }
}
