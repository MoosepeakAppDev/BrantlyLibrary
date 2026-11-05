import SwiftUI

/// Lists every group of likely duplicates so each can be merged or skipped in turn.
struct DuplicateReviewView: View {
    @Environment(LibraryManager.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var hashes: [UUID: String] = [:]
    @State private var checkingFiles = true
    @State private var status = ""
    @State private var preferred: [UUID: UUID] = [:]
    @State private var skipped: Set<UUID> = []
    @State private var merged = 0

    private var groups: [ResearchUtilities.DuplicateGroup] {
        ResearchUtilities.duplicateGroups(library.books, fileHashes: hashes).filter { !skipped.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Review duplicates").font(.title2.bold())
                Spacer()
                if checkingFiles {
                    ProgressView().controlSize(.small)
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("Records are grouped by matching DOI, ISBN, title and author, or identical file contents. Merging keeps the chosen record's citation, combines tags, collections, and notes, and keeps every other file—with its annotations—under Details → Open version. A catalog snapshot is saved first.")
                .font(.callout).foregroundStyle(.secondary)
            if merged > 0 { Text("Merged \(merged) groups.").font(.callout) }
            if groups.isEmpty && !checkingFiles {
                ContentUnavailableView("No duplicates found", systemImage: "checkmark.seal",
                                       description: Text(skipped.isEmpty ? "No records share an identifier, title and author, or file." : "Every remaining group was skipped."))
            } else {
                List(groups) { group in
                    Section {
                        ForEach(group.books) { book in
                            HStack(alignment: .firstTextBaseline) {
                                Image(systemName: choice(for: group) == book.id ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(.teal)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(book.title).font(.headline)
                                    Text([book.author, book.research.kind.rawValue, book.format.rawValue,
                                          book.publicationDateText ?? "", book.research.doi]
                                        .filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary)
                                    Text("Added \(book.addedDate.formatted(date: .abbreviated, time: .omitted)) · \(ByteCountFormatter.string(fromByteCount: book.fileSize, countStyle: .file))" +
                                         (book.research.projects.isEmpty ? "" : " · " + book.research.projects.keys.sorted().joined(separator: ", ")))
                                        .font(.caption2).foregroundStyle(.tertiary)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { preferred[group.id] = book.id }
                            .accessibilityAddTraits(choice(for: group) == book.id ? [.isButton, .isSelected] : .isButton)
                            .accessibilityHint("Keep this record's citation")
                        }
                        HStack {
                            Spacer()
                            Button("Not duplicates") { skipped.insert(group.id) }
                            Button("Merge \(group.books.count) records") { merge(group) }
                                .buttonStyle(.borderedProminent)
                        }
                    } header: {
                        Text(group.reasons.joined(separator: " · "))
                    }
                }
            }
            if let error = library.errorMessage { Text(error).foregroundStyle(.red) }
        }
        .padding(20)
        .frame(width: 760, height: 620)
        .task {
            status = "Comparing files…"
            hashes = await ResearchDocumentIndex().fileHashes(library.books) { done, total in
                status = "Comparing files \(done) of \(total)…"
            }
            checkingFiles = false
        }
    }

    /// Defaults to the most complete record.
    private func choice(for group: ResearchUtilities.DuplicateGroup) -> UUID {
        preferred[group.id] ?? group.books[0].id
    }

    private func merge(_ group: ResearchUtilities.DuplicateGroup) {
        library.mergeBooks(Set(group.books.map(\.id)), keeping: choice(for: group), verified: true)
        if library.errorMessage == nil { merged += 1 }
    }
}
