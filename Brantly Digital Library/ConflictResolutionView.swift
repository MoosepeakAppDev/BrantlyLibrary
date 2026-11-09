import SwiftUI

struct ConflictResolutionView: View {
    @Environment(LibraryManager.self) private var library
    @Environment(\.dismiss) private var dismiss
    let original: Book
    let conflict: Book
    @State private var useConflict: Set<ConflictField> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Resolve Simultaneous Edit").font(.title2.bold())
            Text("Choose which version to use for each group. The two records are replaced by one resolved item.")
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(ConflictField.allCases) { field in
                        GroupBox {
                            VStack(alignment: .leading, spacing: 8) {
                                comparison("Current", field.summary(original))
                                comparison("Other Mac", field.summary(conflict))
                                Toggle("Use the other Mac’s \(field.label.lowercased())", isOn: Binding(
                                    get: { useConflict.contains(field) },
                                    set: { enabled in
                                        if enabled { useConflict.insert(field) }
                                        else { useConflict.remove(field) }
                                    }
                                ))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } label: {
                            Label(field.label, systemImage: field.systemImage)
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Resolve Conflict") {
                    library.resolveConflict(originalID: original.id, conflictID: conflict.id, using: resolvedBook())
                    if library.errorMessage == nil { dismiss() }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(minWidth: 620, minHeight: 640)
    }

    private func comparison(_ name: LocalizedStringKey, _ value: String) -> some View {
        LabeledContent(name) { Text(value.isEmpty ? "—" : value).textSelection(.enabled) }
    }

    private func resolvedBook() -> Book {
        var result = original
        for field in useConflict { field.copy(from: conflict, to: &result) }
        return result
    }
}

private enum ConflictField: String, CaseIterable, Identifiable {
    case identity, publication, identifiers, content, organization
    var id: Self { self }
    var label: String {
        switch self {
        case .identity: "Title and contributors"
        case .publication: "Publication details"
        case .identifiers: "Identifiers"
        case .content: "Abstract and keywords"
        case .organization: "Library organization"
        }
    }
    var systemImage: String {
        switch self {
        case .identity: "person.text.rectangle"
        case .publication: "building.2"
        case .identifiers: "number"
        case .content: "text.alignleft"
        case .organization: "folder"
        }
    }

    func summary(_ book: Book) -> String {
        switch self {
        case .identity: [book.title, book.author, book.research.editors].filter { !$0.isEmpty }.joined(separator: " · ")
        case .publication: [book.publisher, book.publicationPlace, book.publicationDateText, book.research.container]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        case .identifiers: [book.isbn, book.research.doi, book.research.pmid, book.research.arxivID]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        case .content: ([book.description ?? ""] + book.tags).filter { !$0.isEmpty }.joined(separator: " · ")
        case .organization: ([book.category.rawValue, book.genre?.rawValue ?? ""] + book.research.projects.keys.sorted())
            .filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    func copy(from source: Book, to result: inout Book) {
        switch self {
        case .identity:
            result.title = source.title; result.author = source.author
            result.research.kind = source.research.kind; result.research.editors = source.research.editors
        case .publication:
            result.publisher = source.publisher; result.publicationPlace = source.publicationPlace
            result.publicationDate = source.publicationDate; result.publicationDateText = source.publicationDateText
            result.copyrightYear = source.copyrightYear; result.series = source.series; result.seriesIndex = source.seriesIndex
            result.research.container = source.research.container; result.research.volume = source.research.volume
            result.research.issue = source.research.issue; result.research.pages = source.research.pages
            result.research.edition = source.research.edition
        case .identifiers:
            result.isbn = source.isbn; result.research.doi = source.research.doi
            result.research.pmid = source.research.pmid; result.research.arxivID = source.research.arxivID
            result.research.issn = source.research.issn; result.research.url = source.research.url
        case .content:
            result.description = source.description; result.tags = source.tags; result.coverData = source.coverData
        case .organization:
            result.category = source.category; result.genre = source.genre; result.rating = source.rating
            result.flag = source.flag; result.research.projects = source.research.projects
            result.categoryIsUserAssigned = source.categoryIsUserAssigned
            result.genreIsUserAssigned = source.genreIsUserAssigned
        }
    }
}
