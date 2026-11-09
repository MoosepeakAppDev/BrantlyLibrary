import Foundation
import Testing
@testable import Brantly_Digital_Library

@Suite("MLA, Harvard, IEEE, Vancouver and in-text citations")
struct CitationStylesTests {
    private func book(_ kind: ReferenceKind, _ title: String, author: String, configure: (inout Book) -> Void = { _ in }) -> Book {
        var book = Book(title: title, author: author, format: .pdf, filePath: "", fileSize: 1, addedDate: Date())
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

    private var chapter: Book {
        book(.chapter, "Followership in context", author: "Roe, Richard") {
            $0.publicationDateText = "2019"; $0.research.container = "The Oxford handbook of leadership"
            $0.research.editors = "Day, David V.; Antonakis, John"; $0.research.pages = "45–67"
            $0.publisher = "Oxford University Press"; $0.publicationPlace = "New York"
        }
    }

    @Test func mla() {
        #expect(CitationFormatter.markdown(article, style: .mla) ==
            "Doe, Jane Marie, et al. “Transformational leadership and team outcomes.” *Leadership Quarterly*, vol. 32, no. 2, Mar. 2021, pp. 101–20, https://doi.org/10.1016/j.leaqua.2020.101.")
        #expect(CitationFormatter.markdown(chapter, style: .mla) ==
            "Roe, Richard. “Followership in context.” *The Oxford handbook of leadership*, edited by David V. Day and John Antonakis, Oxford University Press, 2019, pp. 45–67.")
    }

    @Test func harvard() {
        #expect(CitationFormatter.plainText(article, style: .harvard) ==
            "Doe, J.M., Smith, J.-P. and Lee, K. (2021) ‘Transformational leadership and team outcomes’, Leadership Quarterly, 32(2), pp. 101–120. Available at: https://doi.org/10.1016/j.leaqua.2020.101.")
    }

    @Test func ieee() {
        #expect(CitationFormatter.plainText(article, style: .ieee) ==
            "J. M. Doe, J.-P. Smith, and K. Lee, “Transformational leadership and team outcomes,” Leadership Quarterly, vol. 32, no. 2, pp. 101–120, Mar. 2021, doi: 10.1016/j.leaqua.2020.101.")
        #expect(CitationFormatter.plainText(chapter, style: .ieee) ==
            "R. Roe, “Followership in context,” in The Oxford handbook of leadership, D. V. Day and J. Antonakis, Eds. New York: Oxford University Press, 2019, pp. 45–67.")
    }

    @Test func vancouverHasNoItalics() {
        let segments = CitationFormatter.segments(article, style: .vancouver)
        #expect(segments.allSatisfy { !$0.italic })
        #expect(CitationFormatter.plainText(article, style: .vancouver) ==
            "Doe JM, Smith JP, Lee K. Transformational leadership and team outcomes. Leadership Quarterly. 2021;32(2):101-20. doi:10.1016/j.leaqua.2020.101")
    }

    @Test func numberedBibliographiesKeepCitationOrder() {
        let entries = CitationFormatter.bibliography([chapter, article], style: .ieee).map { $0.map(\.text).joined() }
        #expect(entries[0].hasPrefix("[1] R. Roe") && entries[1].hasPrefix("[2] J. M. Doe"))
        let alphabetical = CitationFormatter.bibliography([chapter, article], style: .apa).map { $0.map(\.text).joined() }
        #expect(alphabetical[0].hasPrefix("Doe"))
    }

    @Test func inTextCitations() {
        #expect(CitationFormatter.inText([article], style: .apa, page: "105") == "(Doe et al., 2021, p. 105)")
        #expect(CitationFormatter.inText([article], style: .chicago, page: "105") == "(Doe, Smith, and Lee 2021, 105)")
        #expect(CitationFormatter.inText([article], style: .mla, page: "105") == "(Doe et al. 105)")
        #expect(CitationFormatter.inText([chapter, article], style: .apa) == "(Roe, 2019; Doe et al., 2021)")
        #expect(CitationFormatter.inText([chapter, article], style: .ieee) == "[1, 2]")
        let cited = article  // One instance: each `article` access creates a new ID.
        #expect(CitationFormatter.inText([cited], style: .vancouver, numbers: [cited.id: 7]) == "(7)")
        #expect(CitationFormatter.compressNumbers([1, 2, 3, 5, 7, 8]) == "1–3, 5, 7, 8")
    }

    @Test func citationKeys() {
        let lecun = book(.article, "Deep learning", author: "LeCun, Yann") { $0.publicationDateText = "2015" }
        #expect(CitationKeys.suggested(for: lecun) == "lecun2015deep")
        let accented = book(.article, "The Müller effect", author: "Müller-Lüdenscheidt, Hans") { $0.publicationDateText = "2020" }
        #expect(CitationKeys.suggested(for: accented) == "mullerludenscheidt2020muller")
        var keyed = lecun
        keyed.research.citationKey = "custom"
        let assigned = CitationKeys.assigningMissing([keyed, lecun, lecun], library: [])
        #expect(assigned.map(\.research.citationKey) == ["custom", "lecun2015deep", "lecun2015deepa"])
    }
}
