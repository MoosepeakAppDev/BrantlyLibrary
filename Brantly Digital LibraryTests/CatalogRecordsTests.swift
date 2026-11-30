import Foundation
import Testing
@testable import Brantly_Digital_Library

@Suite("Catalog records")
struct CatalogRecordsTests {
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private static func encode(_ library: Library, pretty: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = pretty ? [.sortedKeys, .prettyPrinted] : [.sortedKeys]
        return try encoder.encode(library)
    }

    private static func book(_ title: String) -> Book {
        Book(title: title, author: "Doe, Jane", format: .pdf, filePath: "\(title).pdf", fileSize: 1,
             addedDate: Date(timeIntervalSince1970: 1_700_000_000))
    }

    private static func texts(of layout: CatalogRecords.Layout, in data: Data) -> [String] {
        layout.records.map { String(decoding: data[$0], as: UTF8.self) }
    }

    // MARK: Finding records

    @Test func findsEachRecordWhateverItsContents() throws {
        // Brackets, braces, commas, and escaped quotes inside strings must not end a record.
        let json = #"{"books" : [ {"title":"A } ] , \" {","tags":["x"]} ,{"n":[1,{"m":null}]}, 7 ], "name":"L"}"#
        let data = Data(json.utf8)
        let layout = try #require(CatalogRecords.layout(of: data))
        #expect(Self.texts(of: layout, in: data) == [#"{"title":"A } ] , \" {","tags":["x"]}"#, #"{"n":[1,{"m":null}]}"#, "7"])
        #expect(String(decoding: data[layout.arrayContents], as: UTF8.self) == #" {"title":"A } ] , \" {","tags":["x"]} ,{"n":[1,{"m":null}]}, 7 "#)
    }

    @Test func findsBooksAfterOtherKeysAndInEmptyCatalogs() throws {
        let later = Data(#"{"id":"x","nested":{"books":[1]},"books":[{"a":1}]}"#.utf8)
        #expect(try Self.texts(of: #require(CatalogRecords.layout(of: later)), in: later) == [#"{"a":1}"#])
        let empty = Data(#"{"books":[ ],"name":"L"}"#.utf8)
        #expect(try #require(CatalogRecords.layout(of: empty)).records.isEmpty)
    }

    @Test func rejectsDataWithoutABooksArray() {
        #expect(CatalogRecords.layout(of: Data(#"{"name":"L"}"#.utf8)) == nil)
        #expect(CatalogRecords.layout(of: Data(#"{"books":{"a":1}}"#.utf8)) == nil)
        #expect(CatalogRecords.layout(of: Data(#"{"books":[{"a":1}"#.utf8)) == nil)
        #expect(CatalogRecords.layout(of: Data(#"["books"]"#.utf8)) == nil)
    }

    // MARK: Reusing records

    @Test func rereadingDecodesOnlyChangedRecords() throws {
        var library = Library(name: "L", pathString: ".", books: (0..<20).map { Self.book("Book \($0)") })
        let first = try CatalogRecords.decode(Self.encode(library), reusing: CatalogRecordCache(), decoder: Self.decoder)
        let cache = try #require(first.cache)
        #expect(cache.decodedCount == 20)

        // Another device rates one book, removes one, and adds one.
        library.books[3].rating = 5
        library.books.remove(at: 7)
        library.books.append(Self.book("New"))
        library.projectNames = ["Shelf"]
        let changed = try Self.encode(library)
        let second = try CatalogRecords.decode(changed, reusing: cache, decoder: Self.decoder)

        #expect(second.cache?.decodedCount == 2)
        let full = try Self.decoder.decode(Library.self, from: changed)
        #expect(second.library.books == full.books)
        #expect(second.library.books.map(\.id) == full.books.map(\.id))
        #expect(second.library.projectNames == ["Shelf"])
        #expect(second.library.id == full.id && second.library.name == full.name)
    }

    @Test func manyChangesDecodeTheWholeCatalogAtOnce() throws {
        var library = Library(name: "L", pathString: ".", books: (0..<8).map { Self.book("Book \($0)") })
        let cache = try #require(try CatalogRecords.decode(Self.encode(library), reusing: CatalogRecordCache(), decoder: Self.decoder).cache)
        for index in library.books.indices { library.books[index].rating = 4 }
        let changed = try Self.encode(library)
        let reread = try CatalogRecords.decode(changed, reusing: cache, decoder: Self.decoder)
        #expect(reread.cache?.decodedCount == 8)
        #expect(reread.library.books == (try Self.decoder.decode(Library.self, from: changed)).books)
    }

    @Test func layoutDifferencesOnlyCostReuse() throws {
        let library = Library(name: "L", pathString: ".", books: (0..<5).map { Self.book("Book \($0)") })
        let cache = try #require(try CatalogRecords.decode(Self.encode(library), reusing: CatalogRecordCache(), decoder: Self.decoder).cache)
        let pretty = try Self.encode(library, pretty: true)
        let reread = try CatalogRecords.decode(pretty, reusing: cache, decoder: Self.decoder)
        #expect(reread.cache?.decodedCount == 5)
        #expect(reread.library.books == library.books)
    }

    @Test func savedJSONIsOfferedOnlyForRecordsWithoutInlineCovers() throws {
        var library = Library(name: "L", pathString: ".", books: [Self.book("Plain"), Self.book("Legacy")])
        library.books[1].coverData = Data([1, 2, 3])
        let data = try Self.encode(library)
        let cache = try #require(try CatalogRecords.decode(data, reusing: CatalogRecordCache(), decoder: Self.decoder).cache)
        #expect(Set(cache.encoded.keys) == [library.books[0].id])
        let entry = try #require(cache.encoded[library.books[0].id])
        #expect(entry.book == library.books[0])
        #expect(try Self.decoder.decode(Book.self, from: entry.json) == library.books[0])
    }
}

@MainActor
@Suite("Catalog reloads")
struct CatalogReloadTests {
    @Test func reloadingAfterAnotherDeviceEditsDecodesOnlyTheChange() async throws {
        let library = try TestLibrary()
        for index in 0..<10 { try library.add("Book \(index)") }
        let opened = library.reopened()
        #expect(opened.recordCache?.decodedCount == 10)

        let otherDevice = library.reopened()
        var edited = otherDevice.books[4]
        edited.rating = 5
        otherDevice.updateBook(edited)
        otherDevice.flushPendingSave()

        await opened.reloadInBackground()
        #expect(opened.recordCache?.decodedCount == 1)
        #expect(opened.books.first { $0.id == edited.id }?.rating == 5)
        #expect(opened.books.map(\.id) == otherDevice.books.map(\.id))
        // Paths are still resolved inside the library folder for reused records.
        #expect(opened.books.allSatisfy { $0.filePath.hasPrefix(library.directory.resolvingSymlinksInPath().path) })
    }

    @Test func savingAfterAReloadWritesTheSameCatalogAsAFullEncode() async throws {
        let library = try TestLibrary()
        for index in 0..<4 { try library.add("Book \(index)") }
        let opened = library.reopened()
        var book = opened.books[1]
        book.tags = ["edited"]
        opened.updateBook(book)
        opened.flushPendingSave()

        let data = try Data(contentsOf: library.directory.appendingPathComponent("catalog.json"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        #expect(try encoder.encode(decoder.decode(Library.self, from: data)) == data)
        #expect(library.reopened().books.first { $0.id == book.id }?.tags == ["edited"])
    }

    @Test func mergingWithAnotherDeviceStillKeepsBothEdits() throws {
        let library = try TestLibrary()
        try library.add("Mine")
        try library.add("Theirs")
        for index in 0..<6 { try library.add("Other \(index)") }
        // Both devices open the saved catalog, as after a relaunch.
        let thisDevice = library.reopened()
        var mine = try #require(thisDevice.books.first { $0.title == "Mine" })
        let otherDevice = library.reopened()
        var theirs = try #require(otherDevice.books.first { $0.title == "Theirs" })
        theirs.rating = 2
        otherDevice.updateBook(theirs)
        otherDevice.flushPendingSave()

        mine.rating = 4
        thisDevice.updateBook(mine)
        thisDevice.flushPendingSave()

        #expect(thisDevice.errorMessage == nil)
        // The merge read both catalogs through the cache.
        #expect(thisDevice.recordCache?.decodedCount == 1)
        let ratings = Dictionary(uniqueKeysWithValues: library.reopened().books.map { ($0.title, $0.rating) })
        #expect(ratings.count == 8 && ratings["Mine"] == 4 && ratings["Theirs"] == 2)
    }
}
