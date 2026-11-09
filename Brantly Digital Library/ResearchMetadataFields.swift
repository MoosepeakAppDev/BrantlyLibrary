import SwiftUI

struct ResearchMetadataFields: View {
    @Environment(LibraryManager.self) private var library
    @Binding var draft: Book
    @State private var loading = false
    @State private var message: String?

    private var kind: ReferenceKind { draft.research.kind }

    var body: some View {
        Section("Academic reference") {
            Picker("Reference type", selection: $draft.research.kind) {
                ForEach(ReferenceKind.allCases) { Text($0.rawValue).tag($0) }
            }
            TextField("DOI", text: $draft.research.doi)
            HStack {
                Button("Find DOI in PDF") {
                    if let doi = CrossrefService.detectDOI(in: draft) {
                        draft.research.doi = doi
                        message = "DOI found. Review it before looking up metadata."
                    } else { message = "No DOI found in the first two pages." }
                }
                .disabled(draft.format != .pdf || !draft.hasFile)
                Button("Look up DOI") {
                    loading = true
                    let snapshot = draft
                    Task {
                        defer { loading = false }
                        do {
                            draft = try await CrossrefService.lookup(snapshot)
                            message = "Crossref fields loaded. Review before saving."
                        } catch { message = error.localizedDescription }
                    }
                }
                .disabled(CrossrefService.normalizedDOI(draft.research.doi) == nil)
                if loading { ProgressView().controlSize(.small) }
            }.disabled(loading)
            Text("DOI lookup sends only the DOI to Crossref and fills empty fields. It also sets the reference type.")
                .font(.caption).foregroundStyle(.secondary)
            if let message { Text(message).font(.caption) }

            switch kind {
            case .article:
                TextField("Journal", text: $draft.research.container)
                TextField("Volume", text: $draft.research.volume)
                TextField("Issue", text: $draft.research.issue)
                TextField("Pages (e.g. 123–140)", text: $draft.research.pages)
                TextField("ISSN", text: $draft.research.issn)
            case .chapter:
                TextField("Book title", text: $draft.research.container)
                TextField("Chapter pages (e.g. 45–67)", text: $draft.research.pages)
                TextField("Edition", text: $draft.research.edition)
            case .book:
                TextField("Edition", text: $draft.research.edition)
                TextField("Volume", text: $draft.research.volume)
            case .thesis:
                TextField("University", text: $draft.research.institution)
                TextField("Thesis type (e.g. PhD dissertation)", text: $draft.research.thesisType)
            case .report:
                TextField("Issuing institution", text: $draft.research.institution)
                TextField("Report number", text: $draft.research.reportNumber)
                TextField("Report series", text: $draft.research.container)
            case .conference:
                TextField("Proceedings title", text: $draft.research.container)
                TextField("Pages", text: $draft.research.pages)
            case .preprint:
                TextField("Repository (e.g. arXiv, SSRN, bioRxiv)", text: $draft.research.container)
            case .webpage:
                TextField("Website name", text: $draft.research.container)
            case .newspaper, .magazine:
                TextField(kind.containerLabel, text: $draft.research.container)
                if kind == .magazine {
                    TextField("Volume", text: $draft.research.volume)
                    TextField("Issue", text: $draft.research.issue)
                }
                TextField("Pages", text: $draft.research.pages)
            }
            TextField("URL", text: $draft.research.url)
            TextField("Accessed (for online sources, e.g. 2026-11-05)", text: $draft.research.accessed)
            HStack {
                TextField("PubMed ID", text: $draft.research.pmid)
                TextField("arXiv ID", text: $draft.research.arxivID)
            }
            HStack {
                TextField("Citation key (BibTeX)", text: $draft.research.citationKey)
                Button("Generate") {
                    let taken = Set(library.books.filter { $0.id != draft.id }.map(\.research.citationKey))
                    draft.research.citationKey = CitationKeys.unique(CitationKeys.suggested(for: draft), taken: taken)
                }
            }
            if !draft.research.citationKey.isEmpty,
               library.books.contains(where: { $0.id != draft.id && $0.research.citationKey == draft.research.citationKey }) {
                Text("Another source already uses this key.").font(.caption).foregroundStyle(.orange)
            }
        }
        if [.book, .chapter, .conference].contains(kind) {
            Section(kind == .book ? "Editors" : "Editors of the volume") {
                ContributorListEditor(names: $draft.research.editors, role: "editor")
            }
        }
    }
}

/// Edits a semicolon-separated name list as rows of family and given names.
struct ContributorListEditor: View {
    @Binding var names: String
    let role: String
    @State private var rows: [PersonName] = []

    var body: some View {
        ForEach($rows) { $person in
            ContributorRow(person: $person, role: role) {
                rows.removeAll { $0.id == person.id }
            }
        }
        Button("Add \(role.capitalized)", systemImage: "plus") { rows.append(PersonName()) }
            .buttonStyle(.bordered)
        Text("Leave given names empty for an organization. Order is kept in citations.")
            .font(.caption).foregroundStyle(.secondary)
            .onAppear { rows = PersonName.parse(names) }
            .onChange(of: names) { _, new in
                // External updates, such as a DOI lookup, replace the rows.
                if new != PersonName.format(rows) { rows = PersonName.parse(new) }
            }
            .onChange(of: rows) { _, new in
                let formatted = PersonName.format(new)
                if formatted != names { names = formatted }
            }
    }
}

private struct ContributorRow: View {
    @Binding var person: PersonName
    let role: String
    let remove: () -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Family name")
                        .font(.caption.weight(.medium))
                    TextField("Family name or organization", text: $person.family)
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                    if person.family.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("Required")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("Given names")
                        .font(.caption.weight(.medium))
                    TextField("Given names", text: $person.given)
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                    Text("Leave empty when this contributor is an organization.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                    if person.isOrganization, person.family.contains(" ") {
                        Button("Treat as personal name") {
                            var words = person.family.split(separator: " ").map(String.init)
                            person.family = words.removeLast()
                            person.given = words.joined(separator: " ")
                        }
                        .buttonStyle(.link)
                    }
                    Spacer(minLength: 8)
                    Button("Remove", systemImage: "trash", role: .destructive, action: remove)
                        .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
        } label: {
            Label(person.isOrganization ? "Organization" : "Person", systemImage: person.isOrganization ? "building.2" : "person")
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(role.capitalized) details")
    }

}
