import Foundation
import Testing
@testable import Brantly_Digital_Library

@Suite("Category suggestions")
struct CategorySuggestionTests {
    private func book(
        title: String = "Untitled", subjects: [String] = [], publisher: String? = nil, isbn: String? = nil,
        series: String? = nil, summary: String? = nil, doi: String = ""
    ) -> Book {
        var book = ReferenceImporter.emptyRecord()
        book.title = title
        book.tags = subjects
        book.publisher = publisher
        book.isbn = isbn
        book.series = series
        book.description = summary
        book.research.doi = doi
        return book
    }

    private func category(_ book: Book) -> BookCategory {
        BookCategorySuggester.applySuggestions(to: book).category
    }

    // MARK: Matching

    @Test func nonfictionSubjectsAreNotFiction() {
        #expect(category(book(subjects: ["Nonfiction"])) == .nonFiction)
        #expect(category(book(subjects: ["Non-fiction", "Biography"])) == .nonFiction)
    }

    @Test func termsMatchWholeWordsOnly() {
        #expect(category(book(title: "The Novelty of Dramatic Change", summary: "A novelist's dramatic, manually checked account")) == .uncategorized)
        #expect(category(book(title: "Beloved: A Novel")) == .fiction)
    }

    @Test func criticismOfFictionIsAcademic() {
        #expect(category(book(subjects: ["American fiction -- History and criticism"])) == .academic)
    }

    @Test func deweyFictionClassificationCountsAsFiction() {
        let result = BookCategorySuggester.applySuggestions(to: book(), classifications: ["813/.54"])
        #expect(result.category == .fiction)
    }

    @Test func tradeBlurbsMentioningResearchStayNonAcademic() {
        let blurb = "Drawing on years of research, a gripping account of the world's oceans."
        #expect(category(book(subjects: ["Oceans"], publisher: "Penguin Books", summary: blurb)) == .nonFiction)
    }

    // MARK: Publishers and identifiers

    @Test func universityAndScholarlyPressesAreAcademic() {
        for publisher in ["University of Georgia Press", "Oxford University Press", "Routledge",
                          "Taylor & Francis", "Palgrave Macmillan", "Lynne Rienner Publishers", "The MIT Press",
                          "Brookings Institution Press", "Springer Nature"] {
            #expect(category(book(publisher: publisher)) == .academic, "\(publisher)")
        }
        #expect(!BookCategorySuggester.isAcademicPublisher("Penguin Random House"))
        #expect(!BookCategorySuggester.isAcademicPublisher("Grand Central Publishing"))
    }

    @Test func academicISBNPrefixesWorkWithoutAPublisher() {
        #expect(BookCategorySuggester.isAcademicISBN("978-0-415-12345-7"))  // Routledge
        #expect(BookCategorySuggester.isAcademicISBN("0198501234"))         // Oxford, ISBN-10
        #expect(!BookCategorySuggester.isAcademicISBN("9780140328721"))     // Puffin
        #expect(category(book(isbn: "9781107000001")) == .academic)        // Cambridge
    }

    @Test func doisAndScholarlySeriesAreAcademic() {
        #expect(category(book(doi: "10.4324/9780203000000")) == .academic)
        #expect(category(book(series: "Studies in Security and International Affairs")) == .academic)
    }

    @Test func universityPressMonographWithScholarlySeries() {
        let decision = book(
            title: "The Decision to Attack: Military and Intelligence Cyber Decision-Making",
            subjects: ["Cyberspace operations (Military science)"],
            publisher: "University of Georgia Press", isbn: "9780820349206",
            series: "Studies in Security and International Affairs"
        )
        #expect(category(decision) == .academic)
    }

    // MARK: Weighing evidence

    @Test func fictionSubjectsOutweighAUniversityPress() {
        #expect(category(book(subjects: ["Fiction"], publisher: "University of Chicago Press")) == .fiction)
    }

    @Test func referenceTitlesWinTiesWithScholarlyPublishers() {
        #expect(category(book(title: "The Routledge Handbook of Cyber Security", publisher: "Routledge")) == .reference)
    }

    @Test func articlesAreAcademicByType() {
        var article = book(subjects: ["Fiction"])
        article.research.kind = .article
        #expect(category(article) == .academic)
    }

    // MARK: Defaults and user choices

    @Test func recordsWithoutEvidenceStayUncategorized() {
        let record = ReferenceImporter.emptyRecord()
        #expect(record.category == .uncategorized)
        #expect(category(record) == .uncategorized)
    }

    @Test func bulkResuggestionClearsUnsupportedFictionDefaults() {
        var legacy = book()
        legacy.category = .fiction
        #expect(BookCategorySuggester.applySuggestions(to: legacy).category == .fiction)
        #expect(BookCategorySuggester.applySuggestions(to: legacy, clearingUnsupported: true).category == .uncategorized)
    }

    @Test func choosingAGenreImpliesFiction() {
        var record = book(publisher: "Yale University Press")
        record.genre = .mystery
        record.genreIsUserAssigned = true
        let result = BookCategorySuggester.applySuggestions(to: record)
        #expect(result.category == .fiction)
        #expect(result.genre == .mystery)
    }

    @Test func nonFictionCategoriesClearTheGenre() {
        var record = book(publisher: "Routledge")
        record.category = .fiction
        record.genre = .thriller
        let result = BookCategorySuggester.applySuggestions(to: record)
        #expect(result.category == .academic)
        #expect(result.genre == nil)
    }

    @Test func userAssignedCategoriesAreKept() {
        var record = book(publisher: "Routledge")
        record.category = .nonFiction
        record.categoryIsUserAssigned = true
        #expect(category(record) == .nonFiction)
        #expect(BookCategorySuggester.applySuggestions(to: record, clearingUnsupported: true).category == .nonFiction)
    }
}

@Suite("Category decoding")
struct CategoryDecodingTests {
    /// Encodes a record, then rewrites its category and genre as another app version might.
    private func decoded(category: Any?, genre: Any? = nil) throws -> Book {
        var record = ReferenceImporter.emptyRecord()
        record.category = .fiction
        record.genre = .fantasy
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        object["category"] = category
        object["genre"] = genre
        return try JSONDecoder().decode(Book.self, from: JSONSerialization.data(withJSONObject: object))
    }

    @Test func unknownCategoriesLoadAsUncategorized() throws {
        #expect(try decoded(category: "Poetry").category == .uncategorized)
        #expect(try decoded(category: nil).category == .uncategorized)
    }

    @Test func spellingVariantsAreRecognized() throws {
        #expect(try decoded(category: "Nonfiction").category == .nonFiction)
        #expect(try decoded(category: "Non-Fiction").category == .nonFiction)
        #expect(try decoded(category: "Fiction", genre: "Fantasy").genre == .fantasy)
    }

    @Test func unknownOrMismatchedGenresAreDropped() throws {
        #expect(try decoded(category: "Fiction", genre: "Cozy mystery").genre == nil)
        #expect(try decoded(category: "Academic", genre: "Fantasy").genre == nil)
    }
}

@Suite("Re-suggesting library categories")
@MainActor
struct ResuggestCategoriesTests {
    @Test func updatesAutomaticCategoriesAndKeepsUserChoices() throws {
        let test = try TestLibrary()
        var automatic = ReferenceImporter.emptyRecord()
        automatic.title = "Cyber Persistence Theory"
        automatic.publisher = "Oxford University Press"
        automatic.category = .fiction
        var chosen = ReferenceImporter.emptyRecord()
        chosen.title = "Personal favorite"
        chosen.publisher = "Routledge"
        chosen.category = .nonFiction
        chosen.categoryIsUserAssigned = true
        try test.manager.addBooks([automatic, chosen])

        #expect(test.manager.resuggestAutomaticCategories() == 1)
        let reopened = test.reopened()
        #expect(reopened.books.first { $0.id == automatic.id }?.category == .academic)
        #expect(reopened.books.first { $0.id == chosen.id }?.category == .nonFiction)
    }
}
