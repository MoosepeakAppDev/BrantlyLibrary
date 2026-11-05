import SwiftUI

struct ResearchMetadataFields: View {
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
                .disabled(draft.format != .pdf)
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
            }
            TextField("URL", text: $draft.research.url)
        }
        if kind == .book || kind == .chapter {
            Section(kind == .chapter ? "Editors of the book" : "Editors") {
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
            HStack {
                TextField(person.isOrganization ? "Organization or family name" : "Family name", text: $person.family)
                TextField("Given names", text: $person.given)
                if person.isOrganization, person.family.contains(" ") {
                    // Older entries were often typed "Given Family"; offer a one-click fix.
                    Button("Split name") {
                        var words = person.family.split(separator: " ").map(String.init)
                        let family = words.removeLast()
                        person.given = words.joined(separator: " ")
                        person.family = family
                    }
                    .help("Use the last word as the family name")
                }
                Button { rows.removeAll { $0.id == person.id } } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove \(role)")
            }
        }
        Button("Add \(role)", systemImage: "plus") { rows.append(PersonName()) }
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
