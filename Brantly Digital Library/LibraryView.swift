import SwiftUI

struct LibraryView: View {
    @Environment(LibraryManager.self) private var library
    @Environment(FileImporter.self) private var importer
    @Environment(ReaderWorkspace.self) private var readers
    private var browser: LibraryBrowserState { readers.browser }
    @State private var showStorage = false
    @State private var showResearch = false

    private var filteredBooks: [Book] {
        library.books.filter { book in
            (browser.category == nil || book.category == browser.category) &&
            (browser.format == nil || book.format == browser.format) &&
            (browser.tag.isEmpty || book.tags.contains(browser.tag)) &&
            (browser.query.isEmpty || ([book.title, book.author, book.series ?? ""] + book.tags)
                .contains { $0.localizedStandardContains(browser.query) })
        }.sorted {
            switch browser.sort {
            case "Title": return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            case "Author": return $0.author.localizedStandardCompare($1.author) == .orderedAscending
            case "Rating": return ($0.rating ?? 0) > ($1.rating ?? 0)
            default: return $0.addedDate > $1.addedDate
            }
        }
    }

    var body: some View {
        @Bindable var browser = browser
        @Bindable var importer = importer
        @Bindable var library = library
        NavigationSplitView {
            List {
                Section("LIBRARY") {
                    Button {
                        browser.category = nil
                        browser.format = nil
                        browser.tag = ""
                        browser.query = ""
                    } label: {
                        Label("All books · \(library.books.count)", systemImage: "books.vertical")
                    }
                }
                Section("Research") {
                    Button("Research workspace", systemImage: "rectangle.3.group") { showResearch = true }
                }
                Section("Categories") {
                    Picker("Category", selection: $browser.category) {
                        Text("All categories").tag(nil as BookCategory?)
                        ForEach(BookCategory.allCases) { Text($0.rawValue).tag(Optional($0)) }
                    }
                    .labelsHidden()
                }
                Section("Formats") {
                    Picker("Format", selection: $browser.format) {
                        Text("All formats").tag(nil as BookFormat?)
                        ForEach(BookFormat.allCases) { Text($0.rawValue).tag(Optional($0)) }
                    }
                    .labelsHidden()
                }
                Section("Tags") {
                    Picker("Tag", selection: $browser.tag) {
                        Text("All tags").tag("")
                        ForEach(Array(Set(library.books.flatMap(\.tags))).sorted(), id: \.self) {
                            Text($0).tag($0)
                        }
                    }
                    .labelsHidden()
                }
                Section {
                    Text("A little space for\nyour next great read.")
                        .font(.system(.title3, design: .serif))
                        .foregroundStyle(.secondary)
                        .padding(.vertical)
                }
            }
            .navigationTitle("Brantly")
            .navigationSplitViewColumnWidth(min: 190, ideal: 220)
        } content: {
            BookshelfContent(
                books: filteredBooks,
                libraryIsEmpty: library.books.isEmpty,
                isImporting: importer.isImporting,
                importProgress: importer.importProgress,
                sort: $browser.sort,
                grid: $browser.grid,
                selectedID: $browser.selectedID,
                importBooks: { importer.isPresented = true }
            )
            .frame(minWidth: 350)
            .navigationSplitViewColumnWidth(min: 350, ideal: 560, max: 1000)
            .searchable(text: $browser.query, prompt: "Title, author, series, or tag")
            .toolbar {
                Button { showStorage = true } label: { Label("Library storage", systemImage: "externaldrive") }
                Button { importer.isPresented = true } label: { Label("Import books", systemImage: "plus") }
                    .disabled(importer.isImporting)
            }
        } detail: {
            if readers.dockedBook != nil && readers.placement == .side {
                DockedReaderPanel()
                    .frame(minWidth: 330)
                    .navigationSplitViewColumnWidth(min: 330, ideal: 600)
            } else if let book = library.books.first(where: { $0.id == browser.selectedID }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        BookCard(book: book, selected: false)
                            .frame(maxWidth: 230)
                            .frame(maxWidth: .infinity)
                        HStack {
                            Button(book.format == .pdf ? "Read book" : "Reader details") {
                                var opened = book
                                opened.lastOpenDate = Date()
                                library.updateBook(opened)
                                readers.dock(opened)
                            }
                            .buttonStyle(.borderedProminent)
                            ShareLink(item: URL(fileURLWithPath: book.filePath)) {
                                Label("Share file", systemImage: "square.and.arrow.up")
                            }
                        }
                        LabeledContent("Category", value: book.category.rawValue)
                        if let published = book.publicationDateText {
                            LabeledContent("Published", value: published)
                        } else if let date = book.publicationDate {
                            LabeledContent("Published", value: date.formatted(date: .abbreviated, time: .omitted))
                        }
                        if let publisher = book.publisher { LabeledContent("Publisher", value: publisher) }
                        if let place = book.publicationPlace { LabeledContent("Publication place", value: place) }
                        if let year = book.copyrightYear { LabeledContent("Copyright year", value: year) }
                        LabeledContent("Rating", value: "\(book.rating ?? 0) / 5")
                        LabeledContent("File size", value: ByteCountFormatter.string(fromByteCount: book.fileSize, countStyle: .file))
                        if !book.tags.isEmpty { Text(book.tags.joined(separator: " · ")).foregroundStyle(.teal) }
                        if let description = book.description, !description.isEmpty { Text(description) }
                        Text(book.format == .pdf
                             ? "Choose a markup tool and color, then drag over text to mark passages continuously. Choose Select to stop. Add page notes from the notebook."
                             : "This file is stored in your library. In-app reading and conversion for this browser.format are not available yet.")
                            .font(.callout).foregroundStyle(.secondary)
                        HStack {
                            Menu("Copy citation") {
                                ForEach(CitationStyle.allCases) { style in
                                    Button(style.rawValue) { CitationFormatter.copy([book], style: style) }
                                }
                            }
                            .fixedSize()
                            Button("Export citation (RIS)…") {
                                RISExporter.export(book) { library.errorMessage = $0 }
                            }
                        }
                        Button("Edit metadata") { browser.editing = book }
                        Button("Remove from library", role: .destructive) { browser.removing = book }
                    }
                    .padding(24)
                }
                .navigationTitle("Book details")
            } else {
                VStack(spacing: 12) {
                    Image("LibraryWelcome")
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("Brantly bookshelf")
                    Text("Select a book").font(.title2)
                    Text("Its story starts here.").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sheet(isPresented: $showResearch) { ResearchWorkspaceView() }
        .sheet(isPresented: $showStorage) { LibraryStorageView() }
        .tint(.teal)
        .fileImporter(isPresented: $importer.isPresented, allowedContentTypes: FileImporter.contentTypes, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await importer.importBooks(from: urls, into: library) }
            case .failure(let error): library.errorMessage = error.localizedDescription
            }
        }
        .sheet(item: $browser.editing) { EditMetadataView(book: $0) }
        .alert("Library issue", isPresented: Binding(get: { library.errorMessage != nil }, set: { if !$0 { library.errorMessage = nil } })) {
            Button("OK") { library.errorMessage = nil }
        } message: { Text(library.errorMessage ?? "") }
        .confirmationDialog("Remove this book from your library?", isPresented: Binding(get: { browser.removing != nil }, set: { if !$0 { browser.removing = nil } })) {
            Button("Remove from library", role: .destructive) {
                if let book = browser.removing { library.removeBook(book) }
                browser.removing = nil
            }
        } message: { Text("The original file and managed copy will be kept.") }
    }
}


private struct BookshelfContent: View {
    let books: [Book]
    let libraryIsEmpty: Bool
    let isImporting: Bool
    let importProgress: Double
    @Binding var sort: String
    @Binding var grid: Bool
    @Binding var selectedID: UUID?
    let importBooks: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            BookshelfHeader(count: books.count, sort: $sort, grid: $grid)
                .padding(.horizontal, 16)
            if isImporting {
                ProgressView("Importing books…", value: importProgress)
                    .padding(.horizontal, 16)
            }
            if books.isEmpty {
                ScrollView {
                    VStack(spacing: 14) {
                        Image(systemName: "books.vertical").font(.largeTitle).foregroundStyle(.teal)
                        Text(libraryIsEmpty ? "Make room for your stories" : "No matching books")
                            .font(.title2)
                        Text(libraryIsEmpty ? "Import PDF, EPUB, AZW, AZW3, MOBI, or KEPUB files." : "Try another search or clear your filters.")
                            .foregroundStyle(.secondary)
                        Button("Import books", action: importBooks)
                            .buttonStyle(.borderedProminent)
                            .disabled(isImporting)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(24)
                }
                .frame(maxHeight: .infinity)
            } else if grid {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 140, maximum: 220), spacing: 16, alignment: .top)],
                        alignment: .leading,
                        spacing: 20
                    ) {
                        ForEach(books) { book in
                            Button { selectedID = book.id } label: {
                                BookCard(book: book, selected: selectedID == book.id)
                            }
                            .buttonStyle(.plain)
                            .help("\(book.title) — \(book.author)")
                            .accessibilityAddTraits(selectedID == book.id ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(books, selection: $selectedID) { book in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(book.title).font(.headline).lineLimit(2)
                            Text(book.author).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(book.format.rawValue).font(.caption).fixedSize()
                    }
                    .padding(.vertical, 6)
                    .tag(book.id)
                }
                .listStyle(.inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.top, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct BookshelfHeader: View {
    let count: Int
    @Binding var sort: String
    @Binding var grid: Bool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 20) {
                heading.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                controls.fixedSize()
            }
            VStack(alignment: .leading, spacing: 12) {
                heading
                HStack {
                    controls
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Your bookshelf").font(.system(.largeTitle, design: .serif)).bold()
            Text("\(count) books").foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Picker("Sort books", selection: $sort) {
                Text("Recently added").tag("Recently added")
                Text("Title").tag("Title")
                Text("Author").tag("Author")
                Text("Rating").tag("Rating")
            }
            .labelsHidden()
            .frame(width: 145)
            Button { grid.toggle() } label: {
                Label(grid ? "Show list" : "Show grid", systemImage: grid ? "list.bullet" : "square.grid.2x2")
            }
            .labelStyle(.iconOnly)
            .help(grid ? "Show list" : "Show grid")
        }
    }
}

private struct BookCard: View {
    let book: Book
    let selected: Bool
    @State private var coverImage: NSImage?

    private var color: Color {
        switch book.category {
        case .fiction: .teal
        case .nonFiction: .indigo
        case .academic: .brown
        case .reference: .purple
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RoundedRectangle(cornerRadius: 10)
                .fill(color.gradient)
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: "book.closed")
                            Spacer()
                            Text(book.format.rawValue).font(.caption2).bold()
                        }
                        Spacer(minLength: 8)
                        Text(book.title).font(.system(.headline, design: .serif)).bold().lineLimit(4)
                        Rectangle().frame(width: 30, height: 2)
                        Text(book.author).font(.caption).lineLimit(2)
                    }
                    .padding(16)
                    .foregroundStyle(.white)
                }
                .overlay(alignment: .leading) {
                    Rectangle().fill(.black.opacity(0.12)).frame(width: 5).padding(.leading, 4)
                }
                .overlay {
                    if let coverImage {
                        Image(nsImage: coverImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(.background)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(book.title).font(.headline).lineLimit(2, reservesSpace: true)
            Text(book.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(6)
        .background(selected ? Color.teal.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .task(id: book.coverData) { coverImage = book.coverData.flatMap(NSImage.init(data:)) }
    }
}

struct EditMetadataView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryManager.self) private var library
    @State private var tags: String
    @State private var draft: Book
    @State private var isLoadingMetadata = false
    @State private var metadataMessage: String?

    init(book: Book) {
        _draft = State(initialValue: book)
        _tags = State(initialValue: book.tags.joined(separator: ", "))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Find metadata") {
                    HStack {
                        Button("Scan file + ISBN lookup") { loadMetadata(online: false) }
                        Button("Look up ISBN") { loadMetadata(online: true) }
                            .disabled(BookMetadataService.normalizedISBN(draft.isbn ?? "") == nil)
                        if isLoadingMetadata { ProgressView().controlSize(.small) }
                    }
                    .disabled(isLoadingMetadata)
                    Text("Reads embedded metadata, then the first two PDF pages (with OCR when needed) or EPUB sections. A unique, valid ISBN is sent to Open Library to fill gaps. Review before saving.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let metadataMessage { Text(metadataMessage).font(.callout) }
                }
                TextField("Title", text: $draft.title)
                Section(draft.research.kind == .report ? "Authors or issuing organization" : "Authors") {
                    ContributorListEditor(names: $draft.author, role: "author")
                }
                ResearchMetadataFields(draft: $draft)
                Picker("Category", selection: $draft.category) {
                    ForEach(BookCategory.allCases) { Text($0.rawValue).tag($0) }
                }
                TextField("Tags, separated by commas", text: $tags)
                Stepper("Rating: \(draft.rating ?? 0) / 5", value: Binding(get: { draft.rating ?? 0 }, set: { draft.rating = $0 }), in: 0...5)
                TextField("Series", text: Binding(get: { draft.series ?? "" }, set: { draft.series = $0 }))
                TextField("ISBN", text: Binding(get: { draft.isbn ?? "" }, set: { draft.isbn = $0 }))
                TextField("Publication place", text: Binding(get: { draft.publicationPlace ?? "" }, set: { draft.publicationPlace = $0 }))
                TextField("Copyright year", text: Binding(get: { draft.copyrightYear ?? "" }, set: { draft.copyrightYear = $0 }))
                TextField("Publisher", text: Binding(get: { draft.publisher ?? "" }, set: { draft.publisher = $0 }))
                TextField("Publication date (for example, 2024 or 2024-06-15)", text: Binding(get: { draft.publicationDateText ?? "" }, set: { draft.publicationDateText = $0 }))
                if let data = draft.coverData, let image = NSImage(data: data) {
                    Image(nsImage: image).resizable().scaledToFit().frame(height: 120)
                        .accessibilityLabel("Extracted cover preview")
                }
                TextField("Description", text: Binding(get: { draft.description ?? "" }, set: { draft.description = $0 }), axis: .vertical)
            }
            .formStyle(.grouped)
            .disabled(isLoadingMetadata)
            .navigationTitle("Edit metadata")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        draft.tags = Array(Set(tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
                        library.updateBook(draft)
                        if library.errorMessage == nil { dismiss() }
                    }
                    .disabled(isLoadingMetadata || draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .frame(width: 560, height: 660)
    }
    private func loadMetadata(online: Bool) {
        isLoadingMetadata = true
        metadataMessage = nil
        let snapshot = draft
        Task {
            defer { isLoadingMetadata = false }
            do {
                let metadata: ExtractedMetadata
                if online {
                    metadata = try await OpenLibraryService().fetchMetadata(isbn: snapshot.isbn ?? "")
                } else {
                    metadata = try await BookMetadataService.extract(url: URL(fileURLWithPath: snapshot.filePath), format: snapshot.format)
                }
                draft = metadata.applying(to: draft)
                metadataMessage = (metadata.lookupMessage ?? "Available fields loaded; no unique ISBN was found for automatic lookup.") + " Review before saving."
            } catch {
                metadataMessage = error.localizedDescription
            }
        }
    }

}

#Preview {
    LibraryView().environment(LibraryManager()).environment(FileImporter()).environment(ReaderWorkspace())
        .frame(width: 900, height: 600)
}

private struct BookshelfLayoutPreview: View {
    @State private var sort = "Recently added"
    @State private var grid = true
    @State private var selection: UUID?
    private let books = [
        Book(title: "The Long Way to a Small, Angry Planet", author: "Becky Chambers", format: .epub, filePath: "", fileSize: 0, addedDate: .now),
        Book(title: "Dune", author: "Frank Herbert", format: .azw3, filePath: "", fileSize: 0, addedDate: .now),
        Book(title: "An Illustrated Guide to the Natural World", author: "A very long author name for layout verification", format: .pdf, filePath: "", fileSize: 0, addedDate: .now, category: .reference)
    ]

    var body: some View {
        BookshelfContent(books: books, libraryIsEmpty: false, isImporting: false, importProgress: 0,
                         sort: $sort, grid: $grid, selectedID: $selection, importBooks: {})
    }
}

#Preview("Narrow bookshelf") {
    BookshelfLayoutPreview().frame(width: 350, height: 600)
}

#Preview("Wide bookshelf") {
    BookshelfLayoutPreview().frame(width: 760, height: 650)
}

#Preview("Metadata editor") {
    EditMetadataView(book: Book(title: "A book or article", author: "Author", format: .pdf,
                               filePath: "", fileSize: 0, addedDate: .now))
        .environment(LibraryManager())
}
