import SwiftUI

struct WorkNotesView: View {
    let book: Book
    @State private var passages: [ResearchPassage] = []
    @State private var isLoading = true
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkNotesHeader(count: passages.count)

            if isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Loading notes and annotations…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                ContentUnavailableView("Notes unavailable", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else if passages.isEmpty {
                ContentUnavailableView(
                    "No notes yet",
                    systemImage: "note.text",
                    description: Text("Page notes, annotation comments, highlights, and research notes for this work will appear here.")
                )
            } else {
                List(passages) { passage in
                    WorkNoteRow(
                        pageLabel: passage.pageLabel,
                        source: passage.source,
                        quote: passage.quote,
                        comment: passage.comment
                    )
                }
                .listStyle(.inset)
            }
        }
        .padding(20)
        .task(id: reloadKey) { await load() }
    }

    private var reloadKey: String {
        "\(book.id.uuidString)|\(book.filePath)|\(book.research.hashValue)"
    }

    private func load() async {
        isLoading = true
        error = nil
        do {
            passages = try await ResearchDocumentIndex().scan(
                [book], query: "", scope: [.annotations, .notes], ocr: false
            )
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }
}

private struct WorkNotesHeader: View {
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Reading Notes").font(.title2).bold()
            Text(count == 1 ? "1 saved note or annotation" : "\(count) saved notes and annotations")
                .foregroundStyle(.secondary)
        }
    }
}

private struct WorkNoteRow: View {
    let pageLabel: String
    let source: PassageSource
    let quote: String
    let comment: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label(source.rawValue, systemImage: source.symbol)
                Spacer()
                if !pageLabel.isEmpty { Text("Page \(pageLabel)") }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if !quote.isEmpty {
                Text(quote)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !comment.isEmpty {
                Text(comment)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 5)
    }
}
