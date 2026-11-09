import Foundation
import Testing
@testable import Brantly_Digital_Library

@Suite("Title analysis")
struct TitleAnalysisTests {
    @Test func parsesDownloadedFileNames() {
        let parsed = TitleAnalysis.parse("Rid, Thomas - Cyber War Will Not Take Place (2013) (z-lib.org).pdf")
        #expect(parsed == TitleAnalysis.Parsed(title: "Cyber War Will Not Take Place", author: "Rid, Thomas", year: "2013"))
    }

    @Test func readsTitleThenAuthorWhenTheAuthorComesLast() {
        let parsed = TitleAnalysis.parse("The Hacker and the State - Ben Buchanan")
        #expect(parsed.title == "The Hacker and the State")
        #expect(parsed.author == "Ben Buchanan")
    }

    @Test func turnsUnderscoresIntoSpacesAndFixesCapitals() {
        #expect(TitleAnalysis.parse("cyber_persistence_theory").title == "cyber persistence theory")
        #expect(TitleAnalysis.parse("THE ART OF WAR").title == "The Art of War")
    }

    @Test func leavesOrdinaryTitlesAlone() {
        let parsed = TitleAnalysis.parse("Thinking, Fast and Slow")
        #expect(parsed == TitleAnalysis.Parsed(title: "Thinking, Fast and Slow", author: nil, year: nil))
    }

    @Test func detectsTitleIssues() {
        #expect(TitleAnalysis.issues(title: "cyber_war_2013", fileStem: "cyber_war_2013").contains(.fileName))
        #expect(TitleAnalysis.issues(title: "decision_to_attack").contains(.fileName))
        #expect(TitleAnalysis.issues(title: "Scan 2024-05-01", fileStem: "Scan 2024-05-01").contains(.fileName))
        #expect(TitleAnalysis.issues(title: "Sandworm (z-lib.org)").contains(.downloadTag))
        #expect(TitleAnalysis.issues(title: "Rid, Thomas - Rise of the Machines").contains(.authorInTitle))
        #expect(TitleAnalysis.issues(title: "SANDWORM").contains(.allCaps))
        #expect(TitleAnalysis.issues(title: "The Decision to Attack",
                                     catalogTitle: "The Decision to Attack: Military and Intelligence Cyber Decision-Making")
            == [.missingSubtitle])
        #expect(TitleAnalysis.issues(title: "Sandworm", catalogTitle: "Sandworm").isEmpty)
    }

    @Test func convertsCatalogSentenceCaseToHeadlineCase() {
        #expect(TitleAnalysis.headlineCased("The decision to attack : military and intelligence cyber decision-making /")
            == "The Decision to Attack: Military and Intelligence Cyber Decision-Making")
        #expect(TitleAnalysis.headlineCased("Cyber Persistence Theory") == "Cyber Persistence Theory")
        #expect(TitleAnalysis.headlineCased("The history of NATO in the Cold War") == "The History of NATO in the Cold War")
        #expect(TitleAnalysis.headlineCased("Selling on eBay : a practical guide") == "Selling on eBay: A Practical Guide")
    }

    @Test func scoresTitleSimilarityAndAuthorOverlap() {
        #expect(TitleAnalysis.similarity("The Hacker and the State", "Hacker and the State") == 1)
        #expect(TitleAnalysis.similarity("Sandworm", "The Cuckoo's Egg") == 0)
        #expect(TitleAnalysis.authorsOverlap("Rid, Thomas", "Thomas Rid"))
        #expect(TitleAnalysis.authorsOverlap("Ben Buchanan and Thomas Rid", "Buchanan, Ben"))
        #expect(!TitleAnalysis.authorsOverlap("Greenberg, Andy", "Thomas Rid"))
    }
}

@Suite("Book cleanup")
struct BookCleanupTests {
    private var original: Book {
        var book = ReferenceImporter.emptyRecord()
        book.title = "decision_to_attack"
        book.author = "Unknown author"
        book.tags = ["Cyber"]
        book.category = .fiction
        return book
    }

    private var catalog: ExtractedMetadata {
        ExtractedMetadata(
            title: "The decision to attack : military and intelligence cyber decision-making",
            author: "Brantly, Aaron F.", publicationDate: "2016", publisher: "University of Georgia Press",
            isbn: "9780820349206", publicationPlace: "Athens", series: "Studies in Security and International Affairs",
            keywords: ["Cyberspace operations (Military science)"]
        )
    }

    @Test func catalogRecordsReplaceBibliographicFields() {
        let proposed = BookMatcher.apply(catalog, isbn: "9780820349206", to: original)
        #expect(proposed.title == "The Decision to Attack: Military and Intelligence Cyber Decision-Making")
        #expect(proposed.author == "Brantly, Aaron F.")
        #expect(proposed.publisher == "University of Georgia Press")
        #expect(proposed.isbn == "9780820349206")
        #expect(proposed.tags == ["Cyber", "Cyberspace operations (Military science)"])
        #expect(proposed.category == .academic)
    }

    @Test func onlyChosenFieldGroupsAreApplied() {
        let proposed = BookMatcher.apply(catalog, isbn: "9780820349206", to: original)
        #expect(BookMatcher.changes(original, proposed) == Set(CleanupField.allCases))
        let merged = BookMatcher.merge(original, proposed, fields: [.title, .category])
        #expect(merged.title == proposed.title)
        #expect(merged.category == .academic)
        #expect(merged.author == "Unknown author")
        #expect(merged.publisher == nil)
    }

    @Test func userChosenCategoriesSurviveCatalogMatches() {
        var chosen = original
        chosen.category = .nonFiction
        chosen.categoryIsUserAssigned = true
        #expect(BookMatcher.apply(catalog, isbn: "9780820349206", to: chosen).category == .nonFiction)
    }

    @Test func confidenceRequiresAnISBNOrAClosingSearchMatch() {
        #expect(CleanupMatch.recordISBN.isConfident)
        #expect(CleanupMatch.fileISBN.isConfident)
        #expect(CleanupMatch.titleSearch(score: 0.9).isConfident)
        #expect(!CleanupMatch.titleSearch(score: 0.7).isConfident)
        #expect(!CleanupMatch.none.isConfident)
    }
}
