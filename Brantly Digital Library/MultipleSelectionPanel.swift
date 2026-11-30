import SwiftUI

/// Actions for several selected books, shown in place of a single book's details.
struct MultipleSelectionPanel: View {
    @Environment(LibraryManager.self) private var library
    let books: [Book]
    let browser: LibraryBrowserState
    @State private var message: String?

    private var ids: Set<UUID> { Set(books.map(\.id)) }
    private var bookCount: Int { books.filter { $0.research.kind == .book }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(books.count) items selected").font(.title2.bold())
                #if os(macOS)
                Text("⌘-click to add or remove items, ⇧-click to select a range, or press ⌘A to select all.")
                    .foregroundStyle(.secondary)
                #else
                Text("Tap Select above the shelf, then tap items to add or remove them.")
                    .foregroundStyle(.secondary)
                #endif
            }

            List(books.prefix(200)) { book in
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title).lineLimit(1)
                    Text("\(book.author) · \(book.category.rawValue)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(minHeight: 160, maxHeight: 320)

            VStack(alignment: .leading, spacing: 10) {
                Button("Clean Up Metadata by ISBN for \(bookCount) Book\(bookCount == 1 ? "" : "s")…", systemImage: "wand.and.stars") {
                    browser.cleanUp(ids, in: books)
                }
                .disabled(bookCount == 0)
                .help("Look up each book’s ISBN and review catalog titles, authors, and categories before applying them")

                Button("Find Titles and Authors…", systemImage: "text.magnifyingglass") {
                    browser.findingDetailsIDs = ids
                }
                .help("Check titles and authors against each item’s file and replace any that are missing or that the file doesn’t show")

                Button("Re-suggest Categories", systemImage: "arrow.triangle.2.circlepath") {
                    let changed = library.resuggestAutomaticCategories(for: ids)
                    message = library.errorMessage ?? (changed == 0
                        ? "Every automatic category is already up to date. Categories you chose are kept."
                        : "Updated the category of \(changed) item\(changed == 1 ? "" : "s").")
                }

                Menu("Set Category", systemImage: "tag") {
                    ForEach(BookCategory.allCases) { category in
                        Button(category.rawValue) { setCategory(category) }
                    }
                }
                .fixedSize()

                Divider()

                Button("Remove \(books.count) Items from Library…", systemImage: "trash", role: .destructive) {
                    browser.removingIDs = ids
                }

                Button("Deselect All") { browser.selectedIDs = [] }
                    .linkButtonStyle()
            }

            if let message {
                Text(message).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Assigns a category chosen by the user, which later suggestions will keep.
    private func setCategory(_ category: BookCategory) {
        let updated = books.map { book -> Book in
            var record = book
            record.category = category
            record.categoryIsUserAssigned = true
            if category != .fiction {
                record.genre = nil
                record.genreIsUserAssigned = false
            }
            return record
        }
        library.updateBooks(updated)
        message = library.errorMessage ?? "Set \(books.count) item\(books.count == 1 ? "" : "s") to \(category.rawValue)."
    }
}
