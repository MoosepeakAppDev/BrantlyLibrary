import Foundation
import Testing
@testable import Brantly_Digital_Library

@Suite("Bookshelf sorting")
struct BookSortingTests {
    private func book(_ title: String, author: String = "Doe, Jane", configure: (inout Book) -> Void = { _ in }) -> Book {
        var book = Book(title: title, author: author, format: .pdf, filePath: "/tmp/\(title).pdf", fileSize: 1, addedDate: Date(timeIntervalSince1970: 0))
        configure(&book)
        return book
    }

    @Test func namesSortNaturallyInBothDirections() {
        let books = [book("Chapter 10"), book("chapter 2"), book("Appendix")]
        #expect(BookSorter.sorted(books, by: .name, ascending: true).map(\.title) == ["Appendix", "chapter 2", "Chapter 10"])
        #expect(BookSorter.sorted(books, by: .name, ascending: false).map(\.title) == ["Chapter 10", "chapter 2", "Appendix"])
    }

    @Test func missingValuesStayLastInEitherDirection() {
        let read = book("Read") { $0.lastOpenDate = Date(timeIntervalSince1970: 100) }
        let recent = book("Recent") { $0.lastOpenDate = Date(timeIntervalSince1970: 200) }
        let never = book("Never")
        #expect(BookSorter.sorted([never, read, recent], by: .lastRead, ascending: false).map(\.title) == ["Recent", "Read", "Never"])
        #expect(BookSorter.sorted([never, read, recent], by: .lastRead, ascending: true).map(\.title) == ["Read", "Recent", "Never"])
    }

    @Test func publicationDatesCompareAcrossFormats() {
        let year = book("Year") { $0.publicationDateText = "2021" }
        let month = book("Month") { $0.publicationDateText = "2021-03" }
        let older = book("Older") { $0.publicationDateText = "March 1999" }
        #expect(BookSorter.sorted([year, older, month], by: .publicationDate, ascending: true).map(\.title) == ["Older", "Year", "Month"])
        #expect(BookSorter.publicationSortText(month) == "2021-03-00")
    }

    @Test func authorSortUsesFirstFamilyNameAndUnknownLast() {
        let books = [book("A", author: "Zimmer, Al"), book("B", author: "Unknown author"), book("C", author: "Adams, Zoe; Young, X")]
        #expect(BookSorter.sorted(books, by: .author, ascending: true).map(\.title) == ["C", "A", "B"])
    }

    @Test func sizeTypeAndModifiedDate() {
        let small = book("Small") { $0.fileSize = 10 }
        let large = book("Large") { $0.fileSize = 5_000 }
        #expect(BookSorter.sorted([small, large], by: .size, ascending: false).map(\.title) == ["Large", "Small"])
        let article = book("Article") { $0.research.kind = .article }
        let report = book("Report") { $0.research.kind = .report }
        #expect(BookSorter.sorted([report, article], by: .type, ascending: true).map(\.title) == ["Article", "Report"])
        let modified = [small.id: Date(timeIntervalSince1970: 50), large.id: Date(timeIntervalSince1970: 10)]
        #expect(BookSorter.sorted([large, small], by: .dateModified, ascending: false, modified: modified).map(\.title) == ["Small", "Large"])
    }

    @Test func columnComparatorFollowsSortDirection() {
        let a = book("Alpha"), b = book("Beta")
        #expect(BookColumnComparator(.name, order: .forward).compare(a, b) == .orderedAscending)
        #expect(BookColumnComparator(.name, order: .reverse).compare(a, b) == .orderedDescending)
    }

    @Test func filterCombinesSidebarFiltersAndSearch() {
        let flagged = book("Flagged history") { $0.flag = .red; $0.research.projects["Thesis"] = .inbox }
        let plain = book("Plain history")
        let other = book("Chemistry") { $0.flag = .red }
        let books = [flagged, plain, other]

        #expect(BookFilter(flaggedOnly: true, sort: .name, ascending: true).apply(to: books).map(\.title) == ["Chemistry", "Flagged history"])
        #expect(BookFilter(query: "history", sort: .name, ascending: true).apply(to: books).map(\.title) == ["Flagged history", "Plain history"])
        #expect(BookFilter(projectName: "Thesis").apply(to: books).map(\.id) == [flagged.id])
    }

    @Test func shelfIsReusedUntilBooksOrFilterChange() {
        let cache = BookListCache()
        var books = [book("Beta"), book("Alpha")]
        let byName = BookFilter(sort: .name, ascending: true)
        let first = cache.books(books, filter: byName, modified: [:])
        #expect(first.map(\.title) == ["Alpha", "Beta"])

        // A changed record arrives as a new array and is picked up.
        books[0].title = "Gamma"
        #expect(cache.books(books, filter: byName, modified: [:]).map(\.title) == ["Alpha", "Gamma"])
        #expect(cache.books(books, filter: BookFilter(query: "gam"), modified: [:]).map(\.title) == ["Gamma"])
    }

    @Test func searchIgnoresCaseAndAccentsLikeTheSystemSearch() {
        let books = [book("Über Gödel", author: "Müller, Jürgen"), book("Café society") { $0.tags = ["Économie"] }]
        for query in ["muller", "MÜLLER", "godel", "cafe", "economie"] {
            let expected = books.filter { book in BookSearchText.fields(book).contains { $0.localizedStandardContains(query) } }.map(\.id)
            #expect(BookFilter(query: query).apply(to: books).map(\.id) == expected, "\(query)")
            #expect(!expected.isEmpty)
        }
        // A match must lie within one field, not across the title and author.
        #expect(BookFilter(query: "gödelmüller").apply(to: books).isEmpty)
    }

    @Test func typingNarrowsAndDeletingWidensTheShelf() {
        let cache = BookListCache()
        var books = [book("History of Rome"), book("Histology"), book("Physics"), book("Prehistory")]
        func search(_ query: String) -> [String] {
            cache.books(books, filter: BookFilter(query: query, sort: .name, ascending: true), modified: [:]).map(\.title)
        }
        #expect(search("his") == ["Histology", "History of Rome", "Prehistory"])
        #expect(search("hist") == ["Histology", "History of Rome", "Prehistory"])
        #expect(search("histor") == ["History of Rome", "Prehistory"])
        #expect(search("hi") == ["Histology", "History of Rome", "Prehistory"])
        #expect(search("y") == ["Histology", "History of Rome", "Physics", "Prehistory"])

        // An edited record is searched with its new title.
        books[2].title = "Physical history"
        #expect(search("histor") == ["History of Rome", "Physical history", "Prehistory"])
    }

    @Test func memoRecomputesOnlyWhenRecordsOrInputsChange() {
        struct Inputs: Equatable { var books: BookArrayIdentity; var query: String }
        let memo = ViewMemo<Inputs, Int>()
        var books = [book("One")]
        var computed = 0
        func count(_ query: String) -> Int {
            memo.value(for: Inputs(books: BookArrayIdentity(books: books), query: query)) { computed += 1; return books.count }
        }
        _ = count("a"); _ = count("a")
        #expect(computed == 1)
        _ = count("b")
        #expect(computed == 2)
        books.append(book("Two"))
        #expect(count("b") == 2 && computed == 3)
    }
}

@Suite("Library sidebar summary")
struct LibrarySidebarSummaryTests {
    private func book(tags: [String] = [], projects: [String] = [], conflict: Bool = false) -> Book {
        var book = Book(title: "T", author: "A", format: .pdf, filePath: "", fileSize: 0, addedDate: Date(timeIntervalSince1970: 0))
        book.tags = tags
        for project in projects { book.research.projects[project] = .inbox }
        if conflict { book.conflictOf = UUID() }
        return book
    }

    @Test func countsConflictsCollectionsAndDistinctTags() {
        let summary = LibrarySidebarSummary([
            book(tags: ["History", "History"], projects: ["Thesis"]),
            book(tags: ["history", "Fiction"], projects: ["Thesis", "Course"], conflict: true),
            book()
        ])
        #expect(summary.conflictCount == 1)
        #expect(summary.projectCounts == ["Thesis": 2, "Course": 1])
        #expect(summary.tagCount == 3)
    }

    @Test func listsOnlyTheMostUsedTagsAlphabetically() {
        let limit = LibrarySidebarSummary.shownTagLimit
        // "Common" is on every record; each "rare" tag is on one record.
        let books = (0..<(limit + 10)).map { book(tags: ["Common", "rare \($0)"]) }
        let shown = LibrarySidebarSummary(books).tags(matching: "")
        #expect(shown.count == limit)
        #expect(shown.contains("Common"))
        #expect(shown == shown.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    @Test func searchFindsTagsBeyondTheMostUsed() {
        let limit = LibrarySidebarSummary.shownTagLimit
        var books = (0..<limit).map { book(tags: ["popular \($0)", "popular \($0)b"]) } + (0..<limit).map { book(tags: ["popular \($0)"]) }
        books.append(book(tags: ["Ćeská literatura"]))
        let summary = LibrarySidebarSummary(books)
        #expect(!summary.tags(matching: "").contains("Ćeská literatura"))
        #expect(summary.tags(matching: " ceska ") == ["Ćeská literatura"])
    }
}
