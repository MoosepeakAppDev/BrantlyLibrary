import SwiftUI
import PDFKit

struct ResearchWorkspaceView: View {
    @Environment(LibraryManager.self) private var library
    @Environment(ReaderWorkspace.self) private var readers
    @Environment(\.dismiss) private var dismiss
    var close: (() -> Void)?
    @State private var project = ""
    @State private var smart = "All sources"
    @State private var query = ""
    @State private var mode = "Table"
    @State private var selected: Set<UUID> = []
    @State private var tagName = ""
    @State private var editing: Book?
    @State private var smartName = ""
    @State private var showSaveSmart = false
    @State private var showMerge = false
    @State private var metadataEditing: Book?
    @State private var sort = "Title"
    @State private var showNewCollection = false
    @State private var showCollectionDetails = false
    @State private var confirmDeleteCollection = false
    @State private var ruleSet = SmartRuleSet()
    /// A reference-only record the user tried to open; offers to attach a file.
    @State private var attaching: Book?
    /// Sources whose metadata is being retrieved online.
    @State private var retrieving: [Book]?
    @State private var showDuplicates = false
    @State private var confirmRemove = false
    @State private var showRules = false
    /// Sources with PDF annotations; nil until checked, and only checked when a rule needs it.
    @State private var annotated: Set<UUID>?

    /// Everything `sources` depends on.
    private struct SourcesInputs: Equatable {
        var books: BookArrayIdentity
        var project: String
        var query: String
        var smart: String
        var rules: SmartRuleSet
        var sort: String
        var annotated: Set<UUID>?
    }
    /// The body reads `sources` many times; filtering and sorting a large library each time
    /// stalled the window for seconds.
    @State private var sourcesMemo = ViewMemo<SourcesInputs, [Book]>()

    private var projects: [String] { library.projectNames }
    private var sources: [Book] {
        let inputs = SourcesInputs(books: BookArrayIdentity(books: library.books), project: project, query: query,
                                   smart: smart, rules: ruleSet, sort: sort, annotated: annotated)
        return sourcesMemo.value(for: inputs) {
            filtered(project: project, query: query, smart: smart, rules: ruleSet).sorted {
                switch sort {
                case "Author": return $0.author.localizedStandardCompare($1.author) == .orderedAscending
                case "Year": return ($0.publicationDateText ?? "") > ($1.publicationDateText ?? "")
                case "Rating": return ($0.rating ?? 0) > ($1.rating ?? 0)
                default: return $0.title.localizedStandardCompare($1.title) == .orderedAscending
                }
            }
        }
    }
    /// Every source in the chosen collection, independent of the metadata filters.
    private var projectBooks: [Book] { library.books.filter { project.isEmpty || $0.research.projects[project] != nil } }
    private var chosen: [Book] { sources.filter { selected.contains($0.id) } }
    private var exportSources: [Book] { chosen.isEmpty ? sources : chosen }

    /// Applies a collection, metadata search, preset filter, and rule set. Saved smart
    /// collections use the same function, so their shelves match what opening them shows.
    private func filtered(project: String, query: String, smart: String, rules: SmartRuleSet) -> [Book] {
        let duplicates = smart == "Possible duplicates" ? ResearchUtilities.duplicateIDs(library.books) : []
        return library.books.filter { book in
            (project.isEmpty || book.research.projects[project] != nil) &&
            (query.isEmpty || ([book.title, book.author, book.research.notes, book.research.doi,
                               book.research.findings, book.research.interpretation] + book.tags)
                .contains { $0.localizedStandardContains(query) }) &&
            (smart == "Possible duplicates" ? duplicates.contains(book.id) : matchesSmart(book, smart: smart, project: project)) &&
            rules.matches(book, collection: project, annotated: annotated)
        }
    }

    private func filtered(_ saved: ResearchSmartCollection) -> [Book] {
        filtered(project: saved.project, query: saved.query, smart: saved.filter, rules: saved.rules ?? SmartRuleSet())
    }

    private var needsAnnotations: Bool {
        ruleSet.usesAnnotations || (mode == "Shelves" && library.smartCollections.contains { $0.rules?.usesAnnotations == true })
    }

    private func apply(_ saved: ResearchSmartCollection) {
        project = saved.project
        query = saved.query
        smart = saved.filter
        ruleSet = saved.rules ?? SmartRuleSet()
    }

    private func matchesSmart(_ book: Book, smart: String, project: String) -> Bool {
        switch smart {
        case "Unfiled": return book.research.projects.isEmpty
        case "Missing DOI": return book.research.kind == .article && book.research.doi.isEmpty
        case "Unread": return project.isEmpty
            ? book.lastOpenDate == nil
            : [.inbox, .toRead].contains(book.research.projects[project] ?? .inbox)
        case "Has research notes": return !book.research.notes.isEmpty || !book.research.findings.isEmpty
        case "Possible duplicates": return library.books.contains {
            $0.id != book.id && ResearchUtilities.isPossibleDuplicate(book, $0)
        }
        default: return true
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Text("Research workspace").font(.title2.bold())
                Spacer()
                Button("Done") {
                    if let close { close() } else { dismiss() }
                }
                .fixedSize()
            }
            HStack(spacing: 10) {
                Menu("Export \(exportSources.count) sources") {
                    Section("Copy bibliography") {
                        ForEach(CitationStyle.allCases) { style in
                            Button(style.rawValue) { CitationFormatter.copy(exportSources, style: style) }
                        }
                    }
                    Button("RIS…") { RISExporter.export(exportSources) { library.errorMessage = $0 } }
                    Button("BibTeX…") {
                        // Keys are stored first so later exports reuse them.
                        ResearchUtilities.exportBibTeX(library.assignCitationKeys(exportSources)) { library.errorMessage = $0 }
                    }
                    Button("Evidence matrix (CSV)…") { ResearchUtilities.exportMatrix(exportSources) { library.errorMessage = $0 } }
                }
                .disabled(exportSources.isEmpty)
                .fixedSize()
                Button("Review duplicates…") { showDuplicates = true }
                    .fixedSize()
                Button("Merge selected…") { showMerge = true }
                    .disabled(chosen.count < 2)
                    .fixedSize()
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                Text("Collection")
                    .fixedSize()
                Picker("Collection", selection: $project) {
                    Text("All collections").tag("")
                    ForEach(CollectionKind.allCases) { kind in
                        let names = projects.filter { library.collectionInfo($0).kind == kind }
                        if !names.isEmpty {
                            Section(kind.rawValue) {
                                ForEach(names, id: \.self) { Label($0, systemImage: kind.symbol).tag($0) }
                            }
                        }
                    }
                }
                .labelsHidden()
                .frame(minWidth: 170, idealWidth: 220, maxWidth: 260)
                Menu {
                    Button("New collection…") { showNewCollection = true }
                    if !project.isEmpty {
                        Button("Edit “\(project)”…") { showCollectionDetails = true }
                        Button("Delete “\(project)”…", role: .destructive) { confirmDeleteCollection = true }
                    }
                } label: { Label("Manage collections", systemImage: "folder.badge.gearshape") }
                .fixedSize()
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                Text("Smart collection")
                    .fixedSize()
                Picker("Smart collection", selection: $smart) {
                    ForEach(["All sources", "Unread", "Unfiled", "Missing DOI", "Has research notes", "Possible duplicates"], id: \.self) {
                        Text($0).tag($0)
                    }
                }
                .labelsHidden()
                .frame(minWidth: 150, idealWidth: 190, maxWidth: 220)
                Menu("Saved searches") {
                    ForEach(library.smartCollections) { collection in
                        Menu(collection.name) {
                            Button("Open") { apply(collection) }
                            Button("Delete", role: .destructive) { library.removeSmartCollection(collection.id) }
                        }
                    }
                    Button("Save current filters…") { showSaveSmart = true }
                }
                .fixedSize()
                Button(ruleSet.isEmpty ? "Rules…" : "Rules (\(ruleSet.rules.count))…", systemImage: "line.3.horizontal.decrease.circle") {
                    showRules = true
                }
                .fixedSize()
                Spacer(minLength: 0)
            }
            TextField("Search metadata and research notes", text: $query)
                .textFieldStyle(.roundedBorder)
            if !ruleSet.isEmpty {
                HStack {
                    Image(systemName: "line.3.horizontal.decrease.circle.fill").foregroundStyle(.teal)
                    Text("Rules: " + ruleSet.summary).font(.callout).lineLimit(2)
                    if needsAnnotations && annotated == nil {
                        ProgressView().controlSize(.small)
                        Text("Checking annotations…").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Clear rules") { ruleSet = SmartRuleSet() }
                }
            }
            HStack {
                Picker("Sort", selection: $sort) {
                    ForEach(["Title", "Author", "Year", "Rating"], id: \.self) { Text($0).tag($0) }
                }.frame(width: 170)
                Spacer()
                Text("Select rows with Command-click to organize or export a group.").font(.caption).foregroundStyle(.secondary)
            }
            ResearchModePicker(selection: $mode)
            if mode == "Table" {
                sourceTable
            } else if mode == "Shelves" {
                if project.isEmpty && smart == "All sources" && query.isEmpty && ruleSet.isEmpty {
                    CollectionShelvesView(openCollection: { project = $0 },
                                          openUnfiled: { smart = "Unfiled" },
                                          newCollection: { showNewCollection = true },
                                          smartShelves: library.smartCollections.map { ($0, filtered($0)) },
                                          openSmart: { apply($0) })
                } else {
                    HStack {
                        Button("All shelves", systemImage: "chevron.left") {
                            project = ""; smart = "All sources"; query = ""; ruleSet = SmartRuleSet()
                        }
                        if !project.isEmpty {
                            let info = library.collectionInfo(project)
                            Label(project, systemImage: info.kind.symbol).font(.headline)
                            if !info.summary.isEmpty { Text(info.summary).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        Spacer()
                    }
                    shelves
                }
            } else if mode == "Board" {
                board
            } else if mode == "Evidence" {
                evidence
            } else if mode == "Search everything" {
                ResearchSearchView(books: projectBooks, scopeName: project.isEmpty ? "the whole library" : "“\(project)”",
                                   libraryDirectory: library.directory,
                                   open: { open(file: $0.bookID, page: $0.page, chapterIndex: $0.chapterIndex) },
                                   addToNotebook: project.isEmpty ? nil : { library.addToNotebook([$0], collection: project) })
            } else {
                ResearchNotebookView(collection: project, books: projectBooks) { open(file: $0.bookID, page: $0.page) }
            }
            Divider()
            HStack {
                Text("\(selected.count) selected").font(.caption)
                Menu("Add to collection") {
                    ForEach(projects, id: \.self) { name in
                        Button(name) { library.addToProject(name, ids: Set(chosen.map(\.id))) }
                    }
                    Divider()
                    Button("New collection with selection…") { showNewCollection = true }
                }
                .fixedSize()
                .disabled(chosen.isEmpty)
                TextField("Tag", text: $tagName).frame(maxWidth: 140)
                Button("Tag selected") {
                    let name = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
                    updateChosen { if !$0.tags.contains(name) { $0.tags.append(name) } }
                }.disabled(chosen.isEmpty || tagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Menu("Batch") {
                    Button("Retrieve Metadata…") { retrieving = chosen }
                    Divider()
                    Menu("Remove tag") {
                        ForEach(Array(Set(chosen.flatMap(\.tags))).sorted(), id: \.self) { tag in
                            Button(tag) { updateChosen { $0.tags.removeAll { $0 == tag } } }
                        }
                    }
                    Menu("Set reference type") {
                        ForEach(ReferenceKind.allCases) { kind in
                            Button(kind.rawValue) { updateChosen { $0.research.kind = kind } }
                        }
                    }
                    if !project.isEmpty {
                        Menu("Set reading stage") {
                            ForEach(ReadingStage.allCases) { stage in
                                Button(stage.rawValue) { updateChosen { $0.research.projects[project] = stage } }
                            }
                        }
                        Menu("Move to collection") {
                            // Keeps each source's reading stage in its new collection.
                            ForEach(projects.filter { $0 != project }, id: \.self) { target in
                                Button(target) {
                                    updateChosen {
                                        let stage = $0.research.projects.removeValue(forKey: project) ?? .inbox
                                        $0.research.projects[target] = $0.research.projects[target] ?? stage
                                    }
                                }
                            }
                        }
                        Button("Remove from “\(project)”") { updateChosen { $0.research.projects.removeValue(forKey: project) } }
                    }
                    Divider()
                    Button("Remove from library…", role: .destructive) { confirmRemove = true }
                }
                .fixedSize()
                .disabled(chosen.isEmpty)
            }
            if let error = library.errorMessage { Text(error).foregroundStyle(.red).textSelection(.enabled) }
        }
        .padding(20)
        .frame(minWidth: 600, idealWidth: 760, minHeight: 650, idealHeight: 800)
        .alert("Save smart collection", isPresented: $showSaveSmart) {
            TextField("Name", text: $smartName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let name = smartName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                library.saveSmartCollection(ResearchSmartCollection(name: name, query: query, project: project, filter: smart,
                                                                    rules: ruleSet.isEmpty ? nil : ruleSet))
                smartName = ""
            }
        } message: { Text("Saves the current collection, metadata search, preset filter, and rules. Results update as your library changes.") }
        .sheet(isPresented: $showRules) { SmartRulesEditor(ruleSet: $ruleSet) }
        .sheet(isPresented: Binding(get: { retrieving != nil }, set: { if !$0 { retrieving = nil } })) {
            RetrieveMetadataView(books: retrieving ?? [])
        }
        .fileImporter(isPresented: Binding(get: { attaching != nil }, set: { if !$0 { attaching = nil } }),
                      allowedContentTypes: FileImporter.contentTypes) { result in
            guard let target = attaching else { return }
            attaching = nil
            guard case .success(let url) = result else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do { try library.attachFile(url, to: target.id) }
            catch { library.errorMessage = "Could not attach the file: \(error.localizedDescription)" }
        }
        .fileDialogMessage(Text("“\(attaching?.title ?? "")” is a reference without a file. Choose a PDF or e-book to attach."))
        .sheet(isPresented: $showDuplicates) { DuplicateReviewView() }
        .confirmationDialog("Remove \(chosen.count) sources from your library?", isPresented: $confirmRemove) {
            Button("Remove \(chosen.count) sources", role: .destructive) {
                library.removeBooks(Set(chosen.map(\.id)))
                selected = []
            }
        } message: { Text("Catalog entries are removed. Their files and annotations stay in the library folder, and a catalog snapshot is saved in History.") }
        .task(id: needsAnnotations) {
            guard needsAnnotations, annotated == nil else { return }
            let found = await ResearchDocumentIndex().annotatedSources(library.books)
            if !Task.isCancelled { annotated = found }
        }
        .sheet(isPresented: $showNewCollection) { NewCollectionSheet(selection: Set(chosen.map(\.id))) }
        .sheet(isPresented: $showCollectionDetails) {
            CollectionDetailsSheet(name: project, info: library.collectionInfo(project)) { project = $0 }
        }
        .confirmationDialog("Delete the collection “\(project)”?", isPresented: $confirmDeleteCollection) {
            Button("Delete collection", role: .destructive) {
                library.deleteCollection(project)
                project = ""
            }
        } message: { Text("Sources stay in your library and in other collections. This shelf, its reading stages, and its notebook are removed.") }
        .sheet(item: $metadataEditing) { EditMetadataView(book: $0) }
        .sheet(isPresented: $showMerge) { DuplicateMergeView(books: chosen) }
        .sheet(item: $editing) { ResearchEvidenceEditor(book: $0) }
        .onChange(of: project) { _, _ in selected = [] }
    }

    private var sourceTable: some View {
        Table(sources, selection: $selected) {
            TableColumn("Title") { book in
                Button(book.title) { open(book) }.buttonStyle(.plain)
            }.width(min: 180, ideal: 300)
            TableColumn("Author", value: \.author)
            TableColumn("Type") { Text($0.research.kind.rawValue) }
            TableColumn("Publication") { Text($0.research.container) }
            TableColumn("Year") { Text($0.publicationDateText ?? "") }.width(80)
            TableColumn("Research") { book in
                Menu("Details") {
                    Button("Edit citation metadata") { metadataEditing = book }
                    Menu("Copy citation") {
                        ForEach(CitationStyle.allCases) { style in
                            Button(style.rawValue) { CitationFormatter.copy([book], style: style) }
                        }
                    }
                    Button("Notes & evidence") { editing = book }
                    ForEach(book.alternateDocuments) { file in
                        Button("Open version: " + file.title) { open(file.book(relativeTo: book)) }
                    }
                }
            }.width(130)
        }
    }

    private var shelves: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 220))], spacing: 20) {
                ForEach(sources) { book in
                    VStack(alignment: .leading) {
                        ResearchCover(book: book)
                            .onTapGesture { open(book) }
                        Text(book.title).font(.headline).lineLimit(3)
                        Text(book.author).font(.caption).lineLimit(2)
                        Toggle("Select", isOn: Binding(get: { selected.contains(book.id) }, set: {
                            if $0 { selected.insert(book.id) } else { selected.remove(book.id) }
                        }))
                        Button("Notes & evidence") { editing = book }
                    }
                    .padding(14)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

    private var board: some View {
        VStack {
            if project.isEmpty {
                ContentUnavailableView("Choose a project", systemImage: "rectangle.3.group",
                                       description: Text("Select sources in Table or Shelves, add them to a project, then choose it above."))
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        ForEach(ReadingStage.allCases) { stage in
                            VStack(alignment: .leading) {
                                Text(stage.rawValue).font(.headline)
                                ScrollView {
                                    LazyVStack {
                                        ForEach(sources.filter { $0.research.projects[project] == stage }) { book in
                                            VStack(alignment: .leading, spacing: 8) {
                                                Button(book.title) { open(book) }.buttonStyle(.plain)
                                                Text(book.author).font(.caption).foregroundStyle(.secondary)
                                                Menu("Move to") {
                                                    ForEach(ReadingStage.allCases) { target in
                                                        Button(target.rawValue) { move(book.id, to: target) }
                                                    }
                                                }
                                                Button("Notes & evidence") { editing = book }
                                            }
                                            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                                            .background(.background, in: RoundedRectangle(cornerRadius: 8))
                                            .draggable(book.id.uuidString)
                                        }
                                    }
                                }
                            }
                            .padding(16).frame(width: 228).frame(maxHeight: .infinity)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                            .dropDestination(for: String.self) { ids, _ in
                                let valid = ids.compactMap(UUID.init(uuidString:))
                                for id in valid { move(id, to: stage) }
                                return !valid.isEmpty
                            }
                        }
                    }
                }
            }
        }.frame(maxHeight: .infinity)
    }

    private var evidence: some View {
        Table(sources) {
            TableColumn("Source") { book in Button(book.title) { editing = book }.linkButtonStyle() }
            TableColumn("Question") { Text($0.research.question) }
            TableColumn("Framework") { Text($0.research.framework) }
            TableColumn("Methods") { Text($0.research.methods) }
            TableColumn("Population") { Text($0.research.population) }
            TableColumn("Findings") { Text($0.research.findings) }
            TableColumn("Limitations") { Text($0.research.limitations) }
            TableColumn("Interpretation") { Text($0.research.interpretation) }
        }
    }

    private func updateChosen(_ change: (inout Book) -> Void) {
        var books = chosen
        for index in books.indices { change(&books[index]) }
        library.updateBooks(books)
    }

    private func move(_ id: UUID, to stage: ReadingStage) {
        guard !project.isEmpty, var book = library.books.first(where: { $0.id == id }),
              book.research.projects[project] != nil else { return }
        book.research.projects[project] = stage
        library.updateBooks([book])
    }

    private func open(_ book: Book, page: Int? = nil) {
        guard book.hasFile else {
            attaching = book
            return
        }
        // Record Last Read for the bookshelf sort; alternate versions update their primary record.
        if let primary = library.books.first(where: { $0.id == book.id || $0.alternateDocuments.contains { $0.id == book.id } }) {
            var opened = primary
            opened.lastOpenDate = Date()
            library.updateBooks([opened])
        }
        readers.dock(book)
        if let page, let session = readers.dockedSession {
            session.load(book)
            session.go(to: page)
        }
        dismiss()
    }

    /// Opens the file a passage came from, which may be an alternate version.
    private func open(file id: UUID, page: Int?, chapterIndex: Int? = nil) {
        let allFiles = library.books.flatMap { book in [book] + book.alternateDocuments.map { $0.book(relativeTo: book) } }
        if let book = allFiles.first(where: { $0.id == id }) {
            if let chapterIndex {
                UserDefaults.standard.set(chapterIndex, forKey: "epub.position.chapter.\(book.id.uuidString)")
                UserDefaults.standard.set(0, forKey: "epub.position.scroll.\(book.id.uuidString)")
            }
            open(book, page: page)
        }
    }
}

private struct ResearchModePicker: View {
    @Binding var selection: String
    private let modes = ["Table", "Shelves", "Board", "Evidence", "Notebook", "Search everything"]
    private let columns = Array(repeating: GridItem(.flexible(minimum: 110), spacing: 8), count: 3)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(modes, id: \.self) { mode in
                Button {
                    selection = mode
                } label: {
                    Text(mode)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(selection == mode ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08))
                .foregroundStyle(selection == mode ? Color.accentColor : Color.primary)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(selection == mode ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.15))
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Research workspace view")
    }
}

struct ResearchCover: View {
    @Environment(LibraryManager.self) private var library
    let book: Book
    var height: CGFloat = 190
    @State private var image: PlatformImage?
    var body: some View {
        Group {
            if let image { Image(platformImage: image).resizable().scaledToFit() }
            else { Image(systemName: "doc.richtext").resizable().scaledToFit().padding(height / 6).foregroundStyle(.teal) }
        }
        .frame(height: height).frame(maxWidth: .infinity)
        .accessibilityLabel("Open \(book.title)")
        .task(id: library.coverKey(for: book)) {
            image = await library.coverThumbnailData(for: book).flatMap(PlatformImage.init(data:))
            if image == nil, book.hasFile, book.format == .pdf {
                let url = URL(fileURLWithPath: book.filePath)
                image = await Task.detached(priority: .utility) {
                    guard CloudFile.isLocal(url) else { return nil }
                    return PDFDocument(url: url)?.page(at: 0)?
                        .thumbnail(of: CGSize(width: 220, height: 290), for: .cropBox)
                }.value
            }
        }
    }
}

private struct ResearchEvidenceEditor: View {
    @Environment(ReaderWorkspace.self) private var readers
    @State private var pageMessage: String?
    @Environment(LibraryManager.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Book
    init(book: Book) { _draft = State(initialValue: book) }

    var body: some View {
        VStack {
            Text(draft.title).font(.title2).lineLimit(2)
            Form {
                TextField("Research question", text: $draft.research.question, axis: .vertical)
                TextField("Theoretical framework", text: $draft.research.framework, axis: .vertical)
                TextField("Methods", text: $draft.research.methods, axis: .vertical)
                TextField("Population / setting", text: $draft.research.population, axis: .vertical)
                TextField("Findings", text: $draft.research.findings, axis: .vertical)
                TextField("Limitations", text: $draft.research.limitations, axis: .vertical)
                TextField("Your interpretation", text: $draft.research.interpretation, axis: .vertical)
                TextField("Supporting page label", text: $draft.research.evidencePage)
                Button("Open supporting page in reader") {
                    pageMessage = readers.openReference(draft, pageLabel: draft.research.evidencePage) ? nil : "No matching printed page label found."
                }.disabled(draft.format != .pdf || draft.research.evidencePage.isEmpty)
                if let pageMessage { Text(pageMessage).foregroundStyle(.secondary) }
                TextField("Research notes", text: $draft.research.notes, axis: .vertical)
            }.formStyle(.grouped)
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Save") {
                    library.updateBooks([draft])
                    if library.errorMessage == nil { dismiss() }
                }.buttonStyle(.borderedProminent)
            }
            if let error = library.errorMessage { Text(error).foregroundStyle(.red) }
        }.padding(20).frame(width: 650, height: 650)
    }
}

#Preview("Research workspace") {
    ResearchWorkspaceView()
        .environment(LibraryManager(directory: FileManager.default.temporaryDirectory.appendingPathComponent("BrantlyResearchPreview")))
        .environment(ReaderWorkspace())
        .frame(width: 1100, height: 760)
}

private struct DuplicateMergeView: View {
    let books: [Book]
    @Environment(LibraryManager.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var primaryID: UUID?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Merge duplicate records").font(.title2)
            Text("Choose the preferred citation. Missing fields, tags, project memberships, and research notes are combined. Every PDF and its annotations remain available under Details → Open version.")
            Picker("Preferred record", selection: $primaryID) {
                Text("Choose a record").tag(nil as UUID?)
                ForEach(books) { Text($0.title + " · " + $0.format.rawValue).tag(Optional($0.id)) }
            }
            Text("Conflicting citation fields and reading statuses use the preferred record. A catalog snapshot is saved before merging.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Merge records") {
                    if let primaryID {
                        library.mergeBooks(Set(books.map(\.id)), keeping: primaryID)
                        if library.errorMessage == nil { dismiss() }
                    }
                }.disabled(primaryID == nil)
            }
            if let error = library.errorMessage { Text(error).foregroundStyle(.red) }
        }.padding(24).frame(width: 520)
    }
}
