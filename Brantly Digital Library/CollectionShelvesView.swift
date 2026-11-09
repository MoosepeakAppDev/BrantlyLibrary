import SwiftUI

/// Overview of every collection as a visual shelf, grouped by collection type.
struct CollectionShelvesView: View {
    @Environment(LibraryManager.self) private var library
    let openCollection: (String) -> Void
    let openUnfiled: () -> Void
    let newCollection: () -> Void
    /// Saved smart collections with their current matches.
    var smartShelves: [(collection: ResearchSmartCollection, books: [Book])] = []
    var openSmart: (ResearchSmartCollection) -> Void = { _ in }

    private var unfiled: [Book] { library.books.filter { $0.research.projects.isEmpty } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if library.projectNames.isEmpty {
                    ContentUnavailableView {
                        Label("No collections yet", systemImage: "books.vertical")
                    } description: {
                        Text("Create shelves for research projects, manuscript chapters, courses, and topics. A source can sit on several shelves without copying its file.")
                    } actions: {
                        Button("New collection…", action: newCollection)
                    }
                }
                ForEach(CollectionKind.allCases) { kind in
                    let names = library.projectNames.filter { library.collectionInfo($0).kind == kind }
                    if !names.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Label(kind.rawValue + "s", systemImage: kind.symbol).font(.title3.bold())
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300, maximum: 460))], spacing: 14) {
                                ForEach(names, id: \.self) { name in
                                    Button { openCollection(name) } label: {
                                        ShelfCard(name: name, info: library.collectionInfo(name),
                                                  books: library.books.filter { $0.research.projects[name] != nil },
                                                  stages: library.books.compactMap { $0.research.projects[name] })
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                if !smartShelves.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Smart collections", systemImage: "sparkles.rectangle.stack").font(.title3.bold())
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300, maximum: 460))], spacing: 14) {
                            ForEach(smartShelves, id: \.collection.id) { shelf in
                                Button { openSmart(shelf.collection) } label: {
                                    ShelfCard(name: shelf.collection.name,
                                              info: CollectionInfo(kind: .topic, summary: shelf.collection.rules?.summary ?? ""),
                                              books: shelf.books, stages: [], symbol: "sparkles")
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                if !unfiled.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Not on a shelf", systemImage: "tray").font(.title3.bold())
                        Button(action: openUnfiled) {
                            ShelfCard(name: "Unfiled sources", info: CollectionInfo(kind: .topic, summary: "Sources not in any collection"),
                                      books: unfiled, stages: [])
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: 460)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
    }
}

private struct ShelfCard: View {
    let name: String
    let info: CollectionInfo
    let books: [Book]
    let stages: [ReadingStage]
    var symbol: String?

    private var progress: String {
        ReadingStage.allCases.compactMap { stage in
            let count = stages.filter { $0 == stage }.count
            return count == 0 ? nil : "\(count) \(stage.rawValue.lowercased())"
        }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: symbol ?? info.kind.symbol).foregroundStyle(.teal)
                Text(name).font(.headline).lineLimit(1)
                Spacer()
                Text("\(books.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            // A "shelf": spines of the first few covers resting on a ledge.
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(books.prefix(6)) { ResearchCover(book: $0, height: 86).frame(width: 60) }
                if books.isEmpty {
                    Text("Empty shelf").font(.caption).foregroundStyle(.tertiary).frame(height: 86)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.top, 8)
            .overlay(alignment: .bottom) { Rectangle().fill(.brown.opacity(0.45)).frame(height: 4) }
            if !info.summary.isEmpty { Text(info.summary).font(.caption).lineLimit(2) }
            if !progress.isEmpty { Text(progress).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name), \(info.kind.rawValue), \(books.count) sources")
    }
}

/// Creates a collection, optionally placing the current selection on it.
struct NewCollectionSheet: View {
    @Environment(LibraryManager.self) private var library
    @Environment(\.dismiss) private var dismiss
    let selection: Set<UUID>
    @State private var name = ""
    @State private var info = CollectionInfo()

    var body: some View {
        Form {
            TextField("Name", text: $name)
            Picker("Type", selection: $info.kind) {
                ForEach(CollectionKind.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag($0) }
            }
            TextField("Description (optional)", text: $info.summary, axis: .vertical)
            if !selection.isEmpty { Text("The \(selection.count) selected sources will be added.").font(.caption) }
            if let error = library.errorMessage { Text(error).foregroundStyle(.red) }
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Create") {
                    library.createCollection(name, info: info, adding: selection)
                    if library.errorMessage == nil { dismiss() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .formStyle(.grouped)
        .padding()
        .frame(width: 440)
    }
}

/// Edits the type and description of an existing collection.
struct CollectionDetailsSheet: View {
    @Environment(LibraryManager.self) private var library
    @Environment(\.dismiss) private var dismiss
    let name: String
    let rename: (String) -> Void
    @State private var newName: String
    @State private var info: CollectionInfo

    init(name: String, info: CollectionInfo, rename: @escaping (String) -> Void) {
        self.name = name
        self.rename = rename
        _newName = State(initialValue: name)
        _info = State(initialValue: info)
    }

    var body: some View {
        Form {
            TextField("Name", text: $newName)
            Picker("Type", selection: $info.kind) {
                ForEach(CollectionKind.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag($0) }
            }
            TextField("Description", text: $info.summary, axis: .vertical)
            Text("Renaming updates every source and saved smart collection that uses this collection.")
                .font(.caption).foregroundStyle(.secondary)
            if let error = library.errorMessage { Text(error).foregroundStyle(.red) }
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Save") {
                    let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                    var target = name
                    if trimmed != name {
                        guard library.renameCollection(name, to: trimmed) else { return }
                        target = trimmed
                        rename(trimmed)
                    }
                    library.setCollectionInfo(info, for: target)
                    if library.errorMessage == nil { dismiss() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .formStyle(.grouped)
        .padding()
        .frame(width: 440)
    }
}
