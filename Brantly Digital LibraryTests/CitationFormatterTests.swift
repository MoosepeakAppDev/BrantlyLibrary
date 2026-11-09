import Foundation
import Testing
@testable import Brantly_Digital_Library

@Suite("Citation formatting")
struct CitationFormatterTests {
    @Test func wordContentControlTagRoundTripsRefreshMetadata() throws {
        let sourceIDs = [UUID(), UUID()]
        let payload = WordCitationPayload(
            kind: .citation,
            sourceIDs: sourceIDs,
            style: CitationStyle.apa.rawValue,
            locator: "42–44",
            renderedText: "(Smith, 2024, pp. 42–44)"
        )

        let tag = try #require(payload.contentControlTag)
        let decoded = try #require(WordCitationPayload.decodeContentControlTag(tag))
        #expect(decoded.sourceIDs == sourceIDs)
        #expect(decoded.style == CitationStyle.apa.rawValue)
        #expect(decoded.locator == "42–44")
        #expect(decoded.renderedText.isEmpty)
    }

    @Test func unrelatedWordContentControlIsIgnored() {
        #expect(WordCitationPayload.decodeContentControlTag("customer-address") == nil)
    }

    private func book(_ kind: ReferenceKind, _ title: String, author: String, configure: (inout Book) -> Void = { _ in }) -> Book {
        var book = Book(title: title, author: author, format: .pdf, filePath: "/tmp/x.pdf", fileSize: 1, addedDate: Date())
        book.research.kind = kind
        configure(&book)
        return book
    }

    private var article: Book {
        book(.article, "Transformational leadership and team outcomes", author: "Doe, Jane Marie; Smith, Jean-Paul; Lee, K.") {
            $0.publicationDateText = "2021-03"; $0.research.container = "Leadership Quarterly"; $0.research.volume = "32"
            $0.research.issue = "2"; $0.research.pages = "101-120"; $0.research.doi = "10.1016/j.leaqua.2020.101"
        }
    }

    @Test func apaArticle() {
        #expect(CitationFormatter.markdown(article, style: .apa) ==
            "Doe, J. M., Smith, J.-P., & Lee, K. (2021). Transformational leadership and team outcomes. *Leadership Quarterly*, *32*(2), 101–120. https://doi.org/10.1016/j.leaqua.2020.101")
    }

    @Test func chicagoArticle() {
        #expect(CitationFormatter.markdown(article, style: .chicago) ==
            "Doe, Jane Marie, Jean-Paul Smith, and K. Lee. “Transformational leadership and team outcomes.” *Leadership Quarterly* 32, no. 2 (2021): 101–120. https://doi.org/10.1016/j.leaqua.2020.101.")
    }

    @Test func chapterWithEditors() {
        let chapter = book(.chapter, "Followership in context", author: "Roe, Richard") {
            $0.publicationDateText = "2019"; $0.research.container = "The Oxford handbook of leadership"
            $0.research.editors = "Day, David V.; Antonakis, John"; $0.research.pages = "45–67"
            $0.publisher = "Oxford University Press"; $0.publicationPlace = "New York"
        }
        #expect(CitationFormatter.plainText(chapter, style: .apa) ==
            "Roe, R. (2019). Followership in context. In D. V. Day & J. Antonakis (Eds.), The Oxford handbook of leadership (pp. 45–67). Oxford University Press.")
        #expect(CitationFormatter.plainText(chapter, style: .chicago) ==
            "Roe, Richard. “Followership in context.” In The Oxford handbook of leadership, edited by David V. Day and John Antonakis, 45–67. New York: Oxford University Press, 2019.")
    }

    @Test func editedBookAndEdition() {
        let edited = book(.book, "Handbook of leadership theory", author: "Unknown author") {
            $0.publicationDateText = "2010"; $0.research.editors = "Nohria, Nitin; Khurana, Rakesh"; $0.publisher = "Harvard Business Press"
        }
        #expect(CitationFormatter.plainText(edited, style: .apa) ==
            "Nohria, N., & Khurana, R. (Eds.). (2010). Handbook of leadership theory. Harvard Business Press.")
        let second = book(.book, "Leading change", author: "Kotter, John P.") {
            $0.publicationDateText = "2012"; $0.publisher = "Harvard Business Review Press"; $0.research.edition = "2"
        }
        #expect(CitationFormatter.plainText(second, style: .apa) == "Kotter, J. P. (2012). Leading change (2nd ed.). Harvard Business Review Press.")
    }

    @Test func thesisAndOrganizationReport() {
        let thesis = book(.thesis, "Trust in virtual teams", author: "Brantly, Aaron") {
            $0.publicationDateText = "2016"; $0.research.institution = "Virginia Tech"; $0.research.thesisType = "PhD dissertation"
        }
        #expect(CitationFormatter.plainText(thesis, style: .apa) == "Brantly, A. (2016). Trust in virtual teams [Doctoral dissertation, Virginia Tech].")
        #expect(CitationFormatter.plainText(thesis, style: .chicago) == "Brantly, Aaron. “Trust in virtual teams.” PhD diss., Virginia Tech, 2016.")
        let report = book(.report, "Global health workforce report", author: "World Health Organization") {
            $0.publicationDateText = "2022"; $0.research.institution = "World Health Organization"; $0.research.reportNumber = "WHO-22-1"
        }
        // APA drops the publisher when it is also the author.
        #expect(CitationFormatter.plainText(report, style: .apa) == "World Health Organization. (2022). Global health workforce report (Report No. WHO-22-1).")
    }

    @Test func noAuthorMovesTitleFirstInAPA() {
        let anonymous = book(.article, "An anonymous editorial", author: "") { $0.research.container = "Nature" }
        #expect(CitationFormatter.plainText(anonymous, style: .apa) == "An anonymous editorial. (n.d.). Nature.")
    }

    @Test func nameHelpers() {
        #expect(CitationFormatter.initials("Jean-Paul Marie") == "J.-P. M.")
        #expect(CitationFormatter.initials("K.") == "K.")
        #expect(CitationFormatter.ordinalEdition("2") == "2nd")
        #expect(CitationFormatter.ordinalEdition("13") == "13th")
        #expect(CitationFormatter.ordinalEdition("21") == "21st")
        let many = PersonName.parse((1...22).map { "Author\($0), A." }.joined(separator: "; "))
        #expect(CitationFormatter.apaAuthorList(many).hasSuffix("Author19, A., . . . Author22, A."))
    }

    @Test func bibliographySortsByFirstAuthor() {
        let zeta = book(.book, "Zeta", author: "Adams, Amy")
        let alpha = book(.book, "Alpha", author: "Baker, Bo")
        #expect(CitationFormatter.sortedForBibliography([alpha, zeta]).map(\.title) == ["Zeta", "Alpha"])
    }
}
