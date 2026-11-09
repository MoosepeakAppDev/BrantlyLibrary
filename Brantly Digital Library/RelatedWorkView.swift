import SwiftUI

struct OpenAlexCitationMetricView: View {
    let book: Book
    @State private var work: OpenAlexWork?
    @State private var error: String?

    var body: some View {
        LabeledContent("Citations") {
            if let work {
                HStack(spacing: 6) {
                    Text(work.citationCount, format: .number).monospacedDigit()
                    Text("OpenAlex").foregroundStyle(.secondary)
                    if let url = work.openAlexURL { Link(destination: url) { Image(systemName: "arrow.up.right.square") } }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(work.citationCount) citations according to OpenAlex")
            } else if error != nil {
                Text("Unavailable").foregroundStyle(.secondary).help(error ?? "")
            } else {
                ProgressView().controlSize(.small).accessibilityLabel("Loading citation count")
            }
        }
        .task(id: matchKey) {
            work = nil
            error = nil
            do { work = try await OpenAlexService().lookup(book) }
            catch is CancellationError { }
            catch { self.error = error.localizedDescription }
        }
    }

    private var matchKey: String {
        [book.research.doi, book.research.pmid, book.title, book.author].joined(separator: "|")
    }
}

struct RelatedWorkView: View {
    private enum Section: String, CaseIterable, Identifiable {
        case similar = "Similar"
        case citing = "Citing"
        case references = "References"
        var id: Self { self }
    }

    let book: Book
    @Environment(LibraryManager.self) private var library
    @Environment(\.openURL) private var openURL
    @State private var discovery: OpenAlexDiscovery?
    @State private var selection = Section.similar
    @State private var error: String?
    @State private var importingID: String?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            RelatedWorkHeader(
                citationCount: discovery?.source.citationCount,
                canSearchScholar: scholarURL != nil,
                openScholar: { if let scholarURL { openURL(scholarURL) } }
            )
            Picker("Relationship", selection: $selection) {
                ForEach(Section.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            if let error {
                ContentUnavailableView("Related work unavailable", systemImage: "network.slash", description: Text(error))
                Button("Try Again") { Task { await load() } }
                    .frame(maxWidth: .infinity)
            } else if let discovery {
                let works = works(in: discovery)
                if works.isEmpty {
                    ContentUnavailableView("No results", systemImage: "doc.text.magnifyingglass",
                                           description: Text("OpenAlex did not return works in this relationship."))
                } else {
                    List(works) { work in
                        RelatedWorkRow(
                            work: work,
                            isInLibrary: isInLibrary(work),
                            isImporting: importingID == work.id,
                            importWork: { importWork(work) }
                        )
                    }
                    .listStyle(.inset)
                }
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Matching this item and building its citation neighborhood…")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
            Text("Citation counts and relationships are supplied by OpenAlex and may differ from Google Scholar, Scopus, or Web of Science.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .task(id: matchKey) { await load() }
    }

    private var matchKey: String {
        ([book.research.doi, book.research.pmid, book.title, book.author] + book.tags).joined(separator: "|")
    }

    private var scholarURL: URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "scholar.google.com"
        components.path = "/scholar"
        components.queryItems = [URLQueryItem(name: "q", value: "\"\(book.title)\" \(book.author)")]
        return components.url
    }

    private func works(in result: OpenAlexDiscovery) -> [OpenAlexWork] {
        switch selection {
        case .similar: result.similar
        case .citing: result.citing
        case .references: result.references
        }
    }

    private func load() async {
        discovery = nil
        error = nil
        do { discovery = try await OpenAlexService().discovery(for: book) }
        catch is CancellationError { }
        catch { self.error = error.localizedDescription }
    }

    private func isInLibrary(_ work: OpenAlexWork) -> Bool {
        let doi = work.doi.flatMap(CrossrefService.normalizedDOI)
        return library.books.contains { existing in
            (doi != nil && CrossrefService.normalizedDOI(existing.research.doi) == doi)
                || existing.title.compare(work.title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
    }

    private func importWork(_ work: OpenAlexWork) {
        guard !isInLibrary(work) else { return }
        importingID = work.id
        defer { importingID = nil }
        do {
            try library.addBook(work.referenceRecord())
            message = "Added “\(work.title)” to the library."
        } catch {
            message = "Could not add this work: \(error.localizedDescription)"
        }
    }
}

private struct RelatedWorkHeader: View {
    let citationCount: Int?
    let canSearchScholar: Bool
    let openScholar: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Related Work").font(.title2).bold()
                    if let citationCount {
                        Text("\(citationCount.formatted()) citations in OpenAlex")
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Search Google Scholar", systemImage: "safari", action: openScholar)
                    .disabled(!canSearchScholar)
            }
            Text("Similar combines OpenAlex relationships with title and keyword matching. Citing shows newer works that cite this item; References shows works cited by it.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

private struct RelatedWorkRow: View {
    let work: OpenAlexWork
    let isInLibrary: Bool
    let isImporting: Bool
    let importWork: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(work.title).font(.headline).textSelection(.enabled)
                Spacer(minLength: 8)
                if let url = work.landingPage ?? work.openAlexURL {
                    Link(destination: url) { Image(systemName: "arrow.up.right.square") }
                        .accessibilityLabel("Open work")
                }
            }
            if !work.authors.isEmpty {
                Text(work.authors.prefix(4).formatted(.list(type: .and)))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            HStack(spacing: 12) {
                if let year = work.year { Label(String(year), systemImage: "calendar") }
                Label("\(work.citationCount.formatted()) citations", systemImage: "quote.bubble")
                if work.isOpenAccess { Label("Open access", systemImage: "lock.open") }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            HStack {
                if let source = work.source { Text(source).font(.caption).lineLimit(1) }
                Spacer()
                Button(isInLibrary ? "In Library" : "Add to Library", systemImage: isInLibrary ? "checkmark" : "plus") {
                    importWork()
                }
                .disabled(isInLibrary || isImporting)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 5)
    }
}
