import SwiftUI
import UniformTypeIdentifiers

/// A saved, ordered notebook of passages gathered from a collection's sources.
struct ResearchNotebookView: View {
    @Environment(LibraryManager.self) private var library
    let collection: String
    let books: [Book]
    let open: (NotebookEntry) -> Void

    @State private var gathering = false
    @State private var status = ""
    @State private var task: Task<Void, Never>?
    @State private var editing: NotebookEntry?
    @AppStorage("citationStyle") private var citationStyle = CitationStyle.apa

    private var entries: [NotebookEntry] { library.notebook(collection) }

    var body: some View {
        if collection.isEmpty {
            ContentUnavailableView("Choose a collection", systemImage: "book.pages",
                                   description: Text("Each collection has its own notebook. Choose one above to gather and arrange its highlights."))
        } else {
            VStack(alignment: .leading) {
                HStack {
                    Button("Gather highlights and notes", systemImage: "square.and.arrow.down.on.square") { gather() }
                        .disabled(gathering)
                    if gathering {
                        ProgressView().controlSize(.small)
                        Button("Cancel") { task?.cancel() }
                    }
                    Text(status).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Picker("References", selection: $citationStyle) {
                        ForEach(CitationStyle.allCases) { Text($0.shortName).tag($0) }
                    }
                    .fixedSize()
                    Button("Copy as Markdown") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(markdown(), forType: .string)
                    }
                    .disabled(entries.isEmpty)
                    Button("Export Markdown…") { export() }.disabled(entries.isEmpty)
                }
                Text("Gathering adds only passages that are not already here. Drag to reorder; click a source to return to its page.")
                    .font(.caption).foregroundStyle(.secondary)
                if entries.isEmpty {
                    ContentUnavailableView("Notebook is empty", systemImage: "book.pages",
                                           description: Text("Gather highlights from “\(collection)”, or add results from Search everything."))
                } else {
                    List {
                        ForEach(entries) { entry in
                            NotebookRow(entry: entry, source: source(for: entry),
                                        open: { open(entry) }, edit: { editing = entry }, remove: { remove(entry.id) })
                        }
                        .onMove { from, to in
                            var reordered = entries
                            reordered.move(fromOffsets: from, toOffset: to)
                            library.saveNotebook(reordered, for: collection)
                        }
                        .onDelete { offsets in
                            var remaining = entries
                            remaining.remove(atOffsets: offsets)
                            library.saveNotebook(remaining, for: collection)
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .onDisappear { task?.cancel() }
            .onChange(of: collection) { _, _ in task?.cancel(); status = "" }
            .sheet(item: $editing) { entry in
                NotebookThoughtsEditor(entry: entry) { updated in
                    library.saveNotebook(entries.map { $0.id == updated.id ? updated : $0 }, for: collection)
                }
            }
        }
    }

    private func source(for entry: NotebookEntry) -> Book? {
        library.books.first { $0.id == entry.primaryID }
            ?? library.books.first { $0.alternateDocuments.contains { $0.id == entry.bookID } || $0.id == entry.bookID }
    }

    private func remove(_ id: UUID) {
        library.saveNotebook(entries.filter { $0.id != id }, for: collection)
    }

    private func gather() {
        task?.cancel()
        let (books, target) = (books, collection)
        gathering = true
        status = "Gathering…"
        task = Task {
            do {
                let passages = try await ResearchDocumentIndex().scan(books, query: "", scope: [.annotations, .notes], ocr: false) { done, total in
                    status = "Reading \(done) of \(total)…"
                }
                try Task.checkCancellation()
                let added = library.addToNotebook(passages, collection: target)
                status = added == 0 ? "No new passages" : "Added \(added) new passages"
            } catch is CancellationError {
                status = "Cancelled"
            } catch {
                status = error.localizedDescription
            }
            gathering = false
        }
    }

    /// Markdown keeps the notebook's order. Each passage ends with its full source reference.
    private func markdown() -> String {
        var lines = ["# \(collection) — research notebook", "", "_Exported \(Date().formatted(date: .long, time: .omitted))_", ""]
        for (index, entry) in entries.enumerated() {
            let book = source(for: entry)
            let title = book?.title ?? "Removed source"
            lines.append("## \(index + 1). \(title)" + (entry.pageLabel.isEmpty ? "" : ", p. \(entry.pageLabel)"))
            lines.append("")
            if !entry.quote.isEmpty {
                lines += entry.quote.components(separatedBy: .newlines).map { "> " + $0 }
                lines.append("")
            }
            if !entry.comment.isEmpty { lines += [entry.comment, ""] }
            if !entry.thoughts.isEmpty { lines += ["**My notes:** " + entry.thoughts, ""] }
            if let book { lines += ["— " + inTextCitation(book, page: entry.pageLabel), ""] }
        }
        // A reference list of every source quoted, in the chosen style.
        let cited = CitationFormatter.sortedForBibliography(Array(Set(entries.compactMap { source(for: $0)?.id }))
            .compactMap { id in library.books.first { $0.id == id } })
        if !cited.isEmpty {
            lines += ["## References", ""]
            lines += cited.map { CitationFormatter.markdown($0, style: citationStyle) + "\n" }
        }
        return lines.joined(separator: "\n")
    }

    /// A short pointer to the full reference: (Author, Year, p. X) for APA, (Author Year, X) for Chicago.
    private func inTextCitation(_ book: Book, page: String) -> String {
        let names = PersonName.parse(book.author).map(\.family)
        let who: String
        switch names.count {
        case 0: who = book.title
        case 1: who = names[0]
        case 2: who = names[0] + (citationStyle == .apa ? " & " : " and ") + names[1]
        default: who = names[0] + " et al."
        }
        let year = CitationFormatter.year(book) ?? "n.d."
        if citationStyle == .apa { return "(\(who), \(year)" + (page.isEmpty ? ")" : ", p. \(page))") }
        return "(\(who) \(year)" + (page.isEmpty ? ")" : ", \(page))")
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = collection.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-") + " notebook.md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        let text = markdown()
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try Data(text.utf8).write(to: url, options: .atomic) }
            catch { library.errorMessage = "Could not export notebook: \(error.localizedDescription)" }
        }
    }
}

private struct NotebookRow: View {
    let entry: NotebookEntry
    let source: Book?
    let open: () -> Void
    let edit: () -> Void
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: entry.source.symbol).foregroundStyle(.teal)
                Button(action: open) {
                    Text((source?.title ?? "Removed source") + (entry.pageLabel.isEmpty ? "" : " · p. " + entry.pageLabel))
                        .font(.headline)
                }
                .buttonStyle(.plain)
                .disabled(source == nil)
                Spacer()
                Button(entry.thoughts.isEmpty ? "Add notes" : "Edit notes", action: edit)
                Button(role: .destructive, action: remove) { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove from notebook")
            }
            .font(.caption)
            if !entry.quote.isEmpty {
                Text(entry.quote)
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) { Rectangle().fill(.teal.opacity(0.6)).frame(width: 3) }
                    .textSelection(.enabled)
            }
            if !entry.comment.isEmpty { Text(entry.comment).font(.callout).foregroundStyle(.secondary) }
            if !entry.thoughts.isEmpty { Text(entry.thoughts).font(.callout) }
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Open source", action: open).disabled(source == nil)
            Button("Edit notes", action: edit)
            Button("Remove from notebook", role: .destructive, action: remove)
        }
    }
}

private struct NotebookThoughtsEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: NotebookEntry
    let save: (NotebookEntry) -> Void

    init(entry: NotebookEntry, save: @escaping (NotebookEntry) -> Void) {
        _draft = State(initialValue: entry)
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Notebook notes").font(.title3.bold())
            if !draft.quote.isEmpty { Text(draft.quote).foregroundStyle(.secondary).lineLimit(6) }
            TextEditor(text: $draft.thoughts)
                .font(.body)
                .frame(minHeight: 160)
                .border(.quaternary)
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Save") { save(draft); dismiss() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}
