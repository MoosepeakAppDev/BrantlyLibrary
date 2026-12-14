import SwiftUI

/// Searches document text, annotations, and research notes together.
struct ResearchSearchView: View {
    /// Primary sources to search; alternate versions are included automatically.
    let books: [Book]
    let scopeName: String
    let libraryDirectory: URL
    let open: (ResearchPassage) -> Void
    /// Present when a collection is chosen, so hits can be saved to its notebook.
    let addToNotebook: ((ResearchPassage) -> Void)?

    @State private var query = ""
    @State private var includeText = true
    @State private var includeMetadata = true
    @State private var includeAnnotations = true
    @State private var includeNotes = true
    @State private var includeOCR = false
    @State private var hits: [ResearchPassage] = []
    @State private var searching = false
    @State private var status = ""
    @State private var task: Task<Void, Never>?
    @State private var searchedTerm = ""
    @State private var added: Set<UUID> = []
    @State private var searchID = UUID()

    private var scope: SearchScope {
        var scope: SearchScope = []
        if includeMetadata { scope.insert(.metadata) }
        if includeText { scope.insert(.fullText) }
        if includeAnnotations { scope.insert(.annotations) }
        if includeNotes { scope.insert(.notes) }
        return scope
    }

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                TextField("Search text, highlights, and notes in \(scopeName)", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(search)
                Button("Search", action: search)
                    .keyboardShortcut(.defaultAction)
                    .disabled(searching || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || scope.isEmpty)
                if searching {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { task?.cancel() }
                }
            }
            HStack(spacing: 16) {
                Toggle("Library records", isOn: $includeMetadata)
                Toggle("Document text", isOn: $includeText)
                Toggle("OCR scanned pages", isOn: $includeOCR).disabled(!includeText)
                Toggle("Highlights & comments", isOn: $includeAnnotations)
                Toggle("Research notes", isOn: $includeNotes)
                Spacer()
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            .checkboxToggleStyle()
            Text("OCR runs once per scanned page and is remembered on this Mac. Click a result to open its page.")
                .font(.caption).foregroundStyle(.secondary)
            if hits.isEmpty && !searching && !searchedTerm.isEmpty {
                ContentUnavailableView.search(text: searchedTerm)
            } else {
                List(hits) { hit in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(hit.source.rawValue, systemImage: hit.source.symbol)
                                .font(.caption).foregroundStyle(.teal)
                            Button { open(hit) } label: {
                                Text(hit.title + (hit.pageLabel.isEmpty ? "" : " · p. " + hit.pageLabel)).font(.headline)
                            }
                            .buttonStyle(.plain)
                            .help(hit.page == nil ? "Open source" : "Open at this page")
                            Spacer()
                            if let addToNotebook {
                                Button(added.contains(hit.id) ? "Added" : "Add to notebook") {
                                    addToNotebook(hit)
                                    added.insert(hit.id)
                                }
                                .disabled(added.contains(hit.id))
                            }
                            Button("Copy with source") {
                                Clipboard.copy(hit.citation)
                            }
                        }
                        .font(.caption)
                        Text(highlighted(hit.quote)).textSelection(.enabled)
                        if !hit.comment.isEmpty {
                            Text(highlighted(hit.comment)).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .frame(maxHeight: .infinity)
        .onDisappear { task?.cancel() }
        .onChange(of: books.map(\.id)) { _, _ in task?.cancel(); hits = []; searchedTerm = "" }
    }

    private func highlighted(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        guard !searchedTerm.isEmpty else { return result }
        var start = result.startIndex
        while let range = result[start...].range(of: searchedTerm, options: [.caseInsensitive, .diacriticInsensitive]) {
            result[range].backgroundColor = .yellow.opacity(0.45)
            result[range].inlinePresentationIntent = .stronglyEmphasized
            start = range.upperBound
        }
        return result
    }

    private func search() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, !scope.isEmpty else { return }
        task?.cancel()
        let (books, scope, ocr) = (books, scope, includeOCR && includeText)
        hits = []
        added = []
        searchedTerm = term
        searching = true
        status = "Searching…"
        // A cancelled search finishes later; the token keeps it from overwriting a newer one.
        let token = UUID()
        searchID = token
        task = Task {
            do {
                let result = try await ResearchDocumentIndex().scan(books, query: term, scope: scope, ocr: ocr, libraryDirectory: libraryDirectory) { done, total in
                    if searchID == token { status = "Searching \(done) of \(total)…" }
                }
                try Task.checkCancellation()
                guard searchID == token else { return }
                hits = result
                status = "\(result.count) results in \(Set(result.map(\.primaryID)).count) sources"
            } catch is CancellationError {
                if searchID == token { status = "Cancelled" }
            } catch {
                if searchID == token { status = error.localizedDescription }
            }
            if searchID == token { searching = false }
        }
    }
}
