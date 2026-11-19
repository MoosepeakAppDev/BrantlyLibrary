import Foundation
import Testing
@testable import Brantly_Digital_Library

/// Times the operations that grow with library size, using a library shaped like a real one:
/// thousands of books with covers plus thousands of PDF articles without.
@Suite("Library at scale")
@MainActor
struct LibraryScaleTests {
    static let bookCount = 6_160
    static let articleCount = 9_000

    /// Writes a library folder directly (catalog, files, and covers) so building it is quick.
    static func makeLibrary() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BrantlyScale-" + UUID().uuidString, isDirectory: true)
        let covers = root.appendingPathComponent("Covers", isDirectory: true)
        try FileManager.default.createDirectory(at: covers, withIntermediateDirectories: true)
        let coverBytes = Data(repeating: 7, count: 3_000)
        var books: [Book] = []
        books.reserveCapacity(bookCount + articleCount)
        for index in 0..<(bookCount + articleCount) {
            let isBook = index < bookCount
            let format: BookFormat = isBook && index % 2 == 0 ? .epub : .pdf
            var book = Book(
                title: isBook ? "Book number \(index) on thematic analysis" : "Article \(index): health systems in Ukraine",
                author: "Author\(index % 900), Given",
                format: format,
                filePath: "",
                fileSize: 2_000_000,
                addedDate: Date(timeIntervalSince1970: 1_600_000_000 + Double(index) * 3_600)
            )
            let name = book.id.uuidString + (format == .epub ? ".epub" : ".pdf")
            FileManager.default.createFile(atPath: root.appendingPathComponent(name).path, contents: Data())
            book.filePath = name
            book.tags = ["tag\(index % 40)", "topic\(index % 15)"]
            book.research.container = isBook ? "" : "Journal \(index % 300)"
            book.research.doi = isBook ? "" : "10.1000/\(index)"
            book.description = String(repeating: "Abstract sentence about the subject. ", count: 12)
            if isBook {
                book.coverData = coverBytes
                try coverBytes.write(to: covers.appendingPathComponent(book.id.uuidString + ".cover"))
            }
            books.append(book)
        }
        var portable = Library(name: "Scale", pathString: ".", books: books)
        portable.books = portable.books.map { var copy = $0; copy.coverData = nil; return copy }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(portable).write(to: root.appendingPathComponent("catalog.json"))
        return root
    }

    @Test func measuresLoadSaveFilterAndSort() async throws {
        let clock = ContinuousClock()
        let root = try Self.makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }

        var manager: LibraryManager!
        let load = clock.measure { manager = LibraryManager(directory: root) }
        #expect(manager.books.count == Self.bookCount + Self.articleCount)
        let prepare = await clock.measure { await manager.finishPreparingSaves() }

        // Opening in the background returns at once; the catalog arrives a moment later.
        var opening: LibraryManager!
        let backgroundStart = clock.measure { opening = LibraryManager(directory: root, loadsInBackground: true) }
        let backgroundTotal = await clock.measure { await opening.waitUntilLoaded() } + backgroundStart
        #expect(opening.books.count == Self.bookCount + Self.articleCount)
        print("BACKGROUND blocked=\(backgroundStart) total=\(backgroundTotal)")

        let target = try #require(manager.books.first)
        var edited = target
        edited.rating = 4
        let save = clock.measure { manager.updateBook(edited); manager.flushPendingSave() }
        let secondSave = clock.measure { manager.updateBook(edited); manager.flushPendingSave() }

        let books = manager.books
        let search = clock.measure {
            _ = books.filter { book in
                ([book.title, book.author, book.series ?? "", book.genre?.rawValue ?? "", book.research.container] + book.tags)
                    .contains { $0.localizedStandardContains("ukraine") }
            }
        }
        let cache = BookListCache()
        let shelf = BookFilter(query: "ukraine", sort: .name, ascending: true)
        let firstShelf = clock.measure { _ = cache.books(books, filter: shelf, modified: [:]) }
        let redrawnShelf = clock.measure { _ = cache.books(books, filter: shelf, modified: [:]) }
        print("SHELF first=\(firstShelf) redrawn=\(redrawnShelf)")
        // Typing a word letter by letter, then deleting back to a shorter query.
        var keystrokes: [Duration] = []
        for query in ["h", "he", "hea", "heal", "healt", "health", "heal"] {
            keystrokes.append(clock.measure { _ = cache.books(books, filter: BookFilter(query: query, sort: .name, ascending: true), modified: [:]) })
        }
        print("TYPING \(keystrokes.map { "\($0)" }.joined(separator: " "))")
        let sortByTitle = clock.measure { _ = BookSorter.sorted(books, by: .name, ascending: true) }
        let sortByDate = clock.measure { _ = BookSorter.sorted(books, by: .dateAdded, ascending: false) }

        print("SCALE load=\(load) prepare=\(prepare) firstSave=\(save) secondSave=\(secondSave) search=\(search) sortTitle=\(sortByTitle) sortDate=\(sortByDate) books=\(books.count)")
        #expect(manager.errorMessage == nil)
    }

    // MARK: Path safety (the load fast path must not accept anything the careful check rejects)

    /// Rewrites one catalog entry's path, then reopens the library.
    private func reopen(afterSetting path: String, in test: TestLibrary) throws -> LibraryManager {
        let catalog = test.directory.appendingPathComponent("catalog.json")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: catalog)) as? [String: Any])
        var library = object
        var books = try #require(library["books"] as? [[String: Any]])
        books[0]["filePath"] = path
        library["books"] = books
        try JSONSerialization.data(withJSONObject: library).write(to: catalog)
        return LibraryManager(directory: test.directory)
    }

    @Test func rejectsPathsThatEscapeTheLibrary() throws {
        let test = try TestLibrary()
        try test.add("One")
        for path in ["../outside.pdf", "sub/../../outside.pdf", "/etc/hosts-not-a-library-file"] {
            let reopened = try reopen(afterSetting: path, in: test)
            // Absolute paths keep only their file name (legacy catalogs); the rest must fail to load.
            if path.hasPrefix("/") { #expect(reopened.isAvailable) } else { #expect(!reopened.isAvailable, "\(path)") }
        }
    }

    @Test func rejectsASymbolicLinkPointingOutsideTheLibrary() throws {
        let test = try TestLibrary()
        try test.add("One")
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-" + UUID().uuidString + ".pdf")
        try Data("x".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: test.directory.appendingPathComponent("link.pdf"), withDestinationURL: outside)

        let reopened = try reopen(afterSetting: "link.pdf", in: test)

        #expect(!reopened.isAvailable)
    }

    @Test func loadsOrdinaryAndLegacyAbsolutePaths() throws {
        let test = try TestLibrary()
        let book = try test.add("One")
        let name = URL(fileURLWithPath: book.filePath).lastPathComponent

        let relative = try reopen(afterSetting: name, in: test)
        #expect(relative.books.first?.filePath.hasSuffix("/" + name) == true)

        let legacy = try reopen(afterSetting: "/Users/someone/Old Library/" + name, in: test)
        #expect(legacy.books.first?.filePath.hasSuffix("/" + name) == true)
        #expect(legacy.books.first.map { FileManager.default.fileExists(atPath: $0.filePath) } == true)
    }

    /// Splits load and save time into the pieces that could be sped up.
    @Test func breaksDownTheCosts() throws {
        let clock = ContinuousClock()
        let root = try Self.makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = root.appendingPathComponent("catalog.json")

        var data = Data()
        let read = clock.measure { data = (try? Data(contentsOf: catalog)) ?? Data() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var library: Library?
        let decode = clock.measure { library = try? decoder.decode(Library.self, from: data) }
        let books = try #require(library?.books)

        let resolve = clock.measure {
            let base = root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
            for book in books {
                let file = root.appendingPathComponent(book.filePath).standardizedFileURL.resolvingSymlinksInPath()
                _ = file.path.hasPrefix(base)
            }
        }
        let lexical = clock.measure {
            let base = root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
            for book in books {
                let file = root.appendingPathComponent(book.filePath).standardizedFileURL
                _ = file.path.hasPrefix(base)
            }
        }
        let covers = root.appendingPathComponent("Covers", isDirectory: true)
        let coverReads = clock.measure {
            for book in books.prefix(Self.bookCount) {
                _ = try? Data(contentsOf: covers.appendingPathComponent(book.id.uuidString + ".cover"))
            }
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        var encoded = Data()
        let encode = clock.measure { encoded = (try? encoder.encode(library)) ?? Data() }
        let write = clock.measure { try? encoded.write(to: root.appendingPathComponent("scratch.json"), options: .atomic) }

        print("BREAKDOWN bytes=\(data.count) read=\(read) decode=\(decode) resolveSymlinks=\(resolve) lexicalOnly=\(lexical) coverReads=\(coverReads) encode=\(encode) write=\(write)")
    }
}
