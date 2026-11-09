import Testing
@testable import Brantly_Digital_Library

@Suite("AI reading grounding")
struct AIReadingTests {
    @Test func ranksMatchingPagesAndPreservesPageNumbers() {
        let pages = [
            PDFTextPage(number: 1, text: "A short introduction to libraries."),
            PDFTextPage(number: 2, text: "Retraction alerts identify retracted research and corrections."),
            PDFTextPage(number: 3, text: "Research alerts can include retraction retraction notices.")
        ]

        let matches = PDFGrounding.relevantPages(for: "How do retraction alerts work?", in: pages)

        #expect(matches.map(\.number) == [3, 2])
    }

    @Test func chunksLongDocumentsWithoutLosingContent() {
        let pages = [
            PDFTextPage(number: 1, text: String(repeating: "a", count: 80)),
            PDFTextPage(number: 2, text: String(repeating: "b", count: 80))
        ]

        let chunks = PDFGrounding.chunks(from: pages, maximumCharacters: 100)

        #expect(chunks.count >= 2)
        #expect(chunks.joined().contains(String(repeating: "a", count: 80)))
        #expect(chunks.joined().contains(String(repeating: "b", count: 80)))
    }
}
