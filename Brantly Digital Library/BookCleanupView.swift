import SwiftUI
import UniformTypeIdentifiers

/// What the cleanup tool works on: existing records, or new files to analyze before importing.
struct BookCleanupRequest: Identifiable {
    let id = UUID()
    let mode: BookCleanup.Mode
    var books: [Book] = []
    /// Files to analyze right away, such as new arrivals in the watched folder.
    var files: [URL] = []
    /// Receives the files that were imported or reviewed when the window closes.
    var onFinish: (([URL]) -> Void)?
}

/// Bulk ISBN lookup and title, author, and category review, for library records or new files.
struct BookCleanupView: View {
    @Environment(LibraryManager.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var cleanup: BookCleanup
    @State private var choosingFiles = false
    @State private var onlyChanges = false
    private let request: BookCleanupRequest

    init(request: BookCleanupRequest) {
        self.request = request
        _cleanup = State(initialValue: BookCleanup(mode: request.mode, books: request.books))
    }

    private var isImporting: Bool { cleanup.mode == .importing }

    private var visibleItems: [BookCleanup.Item] {
        guard onlyChanges else { return cleanup.items }
        return cleanup.items.filter { $0.status != .done || !cleanup.effectiveChanges($0).isEmpty || cleanup.decision(for: $0) != .standalone }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            fieldToggles
            Table(visibleItems) {
                TableColumn("") { item in
                    Toggle("Include", isOn: Binding(get: { item.include }, set: { cleanup.setInclude($0, for: item.id) }))
                        .labelsHidden()
                        .disabled(item.status != .done)
                        .accessibilityLabel("Include \(item.original.title)")
                }
                .width(24)
                TableColumn("Current") { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.original.title).lineLimit(2).help(item.original.title)
                        Text(item.original.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .width(min: 180, ideal: 260)
                TableColumn("Proposed") { item in proposedCell(item) }
                    .width(min: 200, ideal: 300)
                TableColumn("Match") { item in matchCell(item) }
                    .width(min: 140, ideal: 180)
                TableColumn("Category") { item in categoryCell(item) }
                    .width(min: 110, ideal: 150)
                TableColumn("ISBN") { item in
                    Text(item.proposal?.proposed.isbn ?? item.original.isbn ?? "—")
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                .width(min: 100, ideal: 120)
            }
            .overlay {
                if cleanup.items.isEmpty {
                    ContentUnavailableView {
                        Label(isImporting ? "Add Books to Analyze" : "No Books Selected", systemImage: "books.vertical")
                    } description: {
                        Text(isImporting
                             ? "Choose files or folders. Each book’s ISBN, title, and category are checked before anything is added."
                             : "Select books in the library first.")
                    } actions: {
                        if isImporting { Button("Add Files or Folders…") { choosingFiles = true } }
                    }
                }
            }
            footer
        }
        .padding(20)
        .frame(minWidth: 1000, minHeight: 620)
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: FileImporter.contentTypes + [.folder],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                cleanup.addFiles(urls)
                cleanup.start(existing: library.books)
            case .failure(let error):
                library.errorMessage = error.localizedDescription
            }
        }
        .task {
            if isImporting, !request.files.isEmpty { cleanup.addFiles(request.files) }
            if !isImporting || !request.files.isEmpty { cleanup.start(existing: library.books) }
        }
        .onDisappear {
            request.onFinish?(cleanup.handledURLs)
            cleanup.close()
        }
    }

    // MARK: Sections

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(isImporting ? "Import and Clean Up Books" : "Clean Up Book Metadata").font(.title2.bold())
                Text("Finds each book’s ISBN — on the record, inside the file, or by searching Open Library by title and author — then proposes the catalog title, authors, publication details, and category. Only checked rows and the fields selected below change.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if isImporting {
                Button("Add Files or Folders…", systemImage: "folder.badge.plus") { choosingFiles = true }
            }
        }
    }

    private var fieldToggles: some View {
        HStack(spacing: 16) {
            Text("Update:").foregroundStyle(.secondary)
            ForEach(CleanupField.allCases) { field in
                Toggle(field.rawValue, isOn: Binding(
                    get: { cleanup.fields.contains(field) },
                    set: { if $0 { cleanup.fields.insert(field) } else { cleanup.fields.remove(field) } }
                ))
                .toggleStyle(.checkbox)
            }
            if isImporting {
                Divider().frame(height: 16)
                Toggle("Combine formats of the same book", isOn: $cleanup.combineFormats)
                    .toggleStyle(.checkbox)
                    .help("Imports an EPUB and a PDF of one book as a single record with two versions, and adds new formats to books already in the library")
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if cleanup.isRunning {
                ProgressView(value: Double(cleanup.completed), total: Double(max(cleanup.items.count, 1)))
                    .frame(width: 160)
                Text("Looked up \(cleanup.completed) of \(cleanup.items.count)").monospacedDigit()
            } else if let message = cleanup.resultMessage {
                Text(message).foregroundStyle(.secondary)
            }
            Toggle("Show only rows with changes", isOn: $onlyChanges).toggleStyle(.checkbox)
            Spacer()
            if cleanup.isRunning {
                Button("Stop") { cleanup.stop() }
            } else if cleanup.items.contains(where: { $0.status == .waiting }) {
                Button("Look Up") { cleanup.start(existing: library.books) }
            }
            Button(isImporting ? importLabel : "Apply to \(cleanup.includedCount) Book\(cleanup.includedCount == 1 ? "" : "s")") {
                cleanup.apply(to: library)
            }
            .buttonStyle(.borderedProminent)
            .disabled(cleanup.includedCount == 0 || cleanup.isRunning || (!isImporting && cleanup.fields.isEmpty))
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }

    private var importLabel: String {
        let counts = cleanup.importCounts
        let books = "Import \(counts.records) Book\(counts.records == 1 ? "" : "s")"
        return counts.formats == 0 ? books : books + " + \(counts.formats) Format\(counts.formats == 1 ? "" : "s")"
    }

    // MARK: Cells

    @ViewBuilder
    private func proposedCell(_ item: BookCleanup.Item) -> some View {
        switch item.status {
        case .waiting: Text("Waiting").foregroundStyle(.secondary)
        case .working: ProgressView().controlSize(.small)
        case .failed(let message): Text(message).foregroundStyle(.red)
        case .done:
            if let proposal = item.proposal {
                let merged = BookMatcher.merge(item.original, proposal.proposed, fields: cleanup.fields)
                let changes = cleanup.effectiveChanges(item)
                VStack(alignment: .leading, spacing: 2) {
                    Text(merged.title)
                        .lineLimit(2)
                        .fontWeight(changes.contains(.title) ? .semibold : .regular)
                        .help(merged.title)
                    Text(merged.author)
                        .font(.caption).lineLimit(1)
                        .foregroundStyle(changes.contains(.authors) ? .primary : .secondary)
                    if changes.contains(.publication) {
                        Text([merged.publisher, merged.publicationDateText].compactMap { $0 }.joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if changes.isEmpty { Text("No changes").font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }

    @ViewBuilder
    private func matchCell(_ item: BookCleanup.Item) -> some View {
        if let proposal = item.proposal {
            VStack(alignment: .leading, spacing: 2) {
                Label(proposal.match.label, systemImage: proposal.match.isConfident ? "checkmark.seal" : "questionmark.circle")
                    .foregroundStyle(proposal.match.isConfident ? .green : .orange)
                    .help(proposal.message)
                if !proposal.issues.isEmpty {
                    Text(proposal.issues.map(\.rawValue).joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                groupingLabel(item)
            }
        }
    }

    @ViewBuilder
    private func groupingLabel(_ item: BookCleanup.Item) -> some View {
        let format = item.original.format.rawValue
        let title = cleanup.relatedTitle(for: item).map { "“\($0)”" } ?? "another record"
        switch cleanup.decision(for: item) {
        case .attach:
            Label("Adds \(format) to \(title)", systemImage: "square.stack")
                .font(.caption).foregroundStyle(.teal).lineLimit(2)
        case .duplicate:
            Label("Duplicate \(format) of \(title)", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange).lineLimit(2)
        case .primary:
            Label("Main record; other formats attach", systemImage: "square.stack.fill")
                .font(.caption).foregroundStyle(.secondary)
        case .standalone:
            EmptyView()
        }
    }

    @ViewBuilder
    private func categoryCell(_ item: BookCleanup.Item) -> some View {
        if let proposal = item.proposal {
            let merged = BookMatcher.merge(item.original, proposal.proposed, fields: cleanup.fields)
            if merged.category != item.original.category {
                Text("\(item.original.category.rawValue) → \(merged.category.rawValue)")
                    .accessibilityLabel("Category changes from \(item.original.category.rawValue) to \(merged.category.rawValue)")
            } else {
                Text(merged.category.rawValue).foregroundStyle(.secondary)
            }
            if let genre = merged.genre { Text(genre.rawValue).font(.caption).foregroundStyle(.secondary) }
        }
    }
}
