import Foundation
import Testing
@testable import Brantly_Digital_Library

@Suite("Automatic categories and genres")
struct AutomaticCategoryTests {
    @Test func infersAcademicCategoryFromReferenceType() {
        var book = ReferenceImporter.emptyRecord()
        book.research.kind = .conference
        #expect(BookCategorySuggester.applySuggestions(to: book).category == .academic)
    }

    @Test func infersFictionGenreFromMetadata() {
        var book = ReferenceImporter.emptyRecord()
        book.category = .fiction
        book.tags = ["Science fiction", "Space opera"]
        #expect(BookCategorySuggester.applySuggestions(to: book).genre == .scienceFiction)
    }

    @Test func preservesUserAssignedCategoryAndGenre() {
        var book = ReferenceImporter.emptyRecord()
        book.research.kind = .article
        book.category = .fiction
        book.genre = .historical
        book.categoryIsUserAssigned = true
        book.genreIsUserAssigned = true
        book.tags = ["Science fiction"]
        let result = BookCategorySuggester.applySuggestions(to: book)
        #expect(result.category == .fiction)
        #expect(result.genre == .historical)
    }
}

@Suite("Book metadata merging")
struct BookMetadataMergingTests {
    @Test func isbnEditionWinsConflictsAndKeepsLocalOnlyFields() {
        let local = ExtractedMetadata(title: "Scanner filename", author: "Unknown",
                                      publicationDate: nil, publisher: nil, isbn: "9780140328721",
                                      coverData: Data([1, 2, 3]), publicationPlace: "London")
        let edition = ExtractedMetadata(title: "Matilda", author: "Roald Dahl",
                                        publicationDate: "1988", publisher: "Puffin", isbn: "9780140328721")

        let merged = edition.fillingGaps(from: local)

        #expect(merged.title == "Matilda")
        #expect(merged.author == "Roald Dahl")
        #expect(merged.publisher == "Puffin")
        #expect(merged.publicationPlace == "London")
        #expect(merged.coverData == Data([1, 2, 3]))
    }
}

@Suite("OpenAlex records")
struct OpenAlexRecordTests {
    @Test func discoveryResultBecomesReferenceOnlyLibraryRecord() {
        let work = OpenAlexWork(
            id: "https://openalex.org/W123", title: "A Related Study",
            authors: ["Jane Smith", "Robert Jones"], year: 2024, citationCount: 17,
            doi: "https://doi.org/10.1000/example", source: "Example Journal",
            isOpenAccess: true, landingPage: URL(string: "https://example.org/article"),
            relatedWorkIDs: [], referencedWorkIDs: [], type: "article"
        )

        let book = work.referenceRecord()

        #expect(book.title == "A Related Study")
        #expect(book.author == "Smith, Jane; Jones, Robert")
        #expect(book.publicationDateText == "2024")
        #expect(book.research.doi == "10.1000/example")
        #expect(book.research.container == "Example Journal")
        #expect(book.research.kind == .article)
        #expect(!book.hasFile)
    }
}

@Suite("ISBN catalog reconciliation")
struct ISBNCatalogReconciliationTests {
    @Test func libraryOfCongressMARCMapsRolesAndPublicationStatement() throws {
        let xml = """
        <searchRetrieveResponse xmlns:zs="http://www.loc.gov/zing/srw/">
          <zs:recordData><record xmlns="http://www.loc.gov/MARC21/slim">
            <datafield tag="245"><subfield code="a">US national cybersecurity :</subfield><subfield code="b">international politics, concepts and organization /</subfield></datafield>
            <datafield tag="264" ind2="1"><subfield code="a">London ;</subfield><subfield code="a">New York :</subfield><subfield code="b">Routledge,</subfield><subfield code="c">2017.</subfield></datafield>
            <datafield tag="700"><subfield code="a">Van Puyvelde, Damien,</subfield><subfield code="e">editor.</subfield></datafield>
            <datafield tag="700"><subfield code="a">Brantly, Aaron Franklin,</subfield><subfield code="e">editor.</subfield></datafield>
            <datafield tag="650"><subfield code="a">Cybersecurity</subfield><subfield code="x">Political aspects.</subfield></datafield>
          </record></zs:recordData>
        </searchRetrieveResponse>
        """

        let metadata = try #require(LibraryOfCongressService.parseMARCXML(Data(xml.utf8), isbn: "9780367150679"))

        #expect(metadata.title == "US national cybersecurity: international politics, concepts and organization")
        #expect(metadata.editors == "Van Puyvelde, Damien; Brantly, Aaron Franklin")
        #expect(metadata.publicationPlace == "London; New York")
        #expect(metadata.publisher == "Routledge")
        #expect(metadata.publicationDate == "2017")
        #expect(metadata.keywords == ["Cybersecurity — Political aspects"])
        #expect(metadata.suggestedCategory == .academic)
    }

    @Test func joinsTitleAndSubtitleWithoutDuplicatingSubtitle() {
        #expect(OpenLibraryService.combinedTitle("The Book", subtitle: "A Longer Story") == "The Book: A Longer Story")
        #expect(OpenLibraryService.combinedTitle("The Book: A Longer Story", subtitle: "A Longer Story") == "The Book: A Longer Story")
    }

    @Test func keepsAllEditedVolumeCreatorsInEditorField() {
        let openLibrary = ExtractedMetadata(
            title: "Collected Essays",
            author: nil,
            editors: "Smith, Jane; Jones, Robert",
            isbn: "9780262035613"
        )
        let google = ExtractedMetadata(
            title: "Collected Essays: New Perspectives",
            author: "Smith, Jane; Jones, Robert",
            isbn: "9780262035613"
        )

        let merged = openLibrary.mergingCatalogRecord(google)

        #expect(merged.title == "Collected Essays: New Perspectives")
        #expect(merged.editors == "Smith, Jane; Jones, Robert")
        #expect(merged.author == nil)
        let book = merged.applying(to: ReferenceImporter.emptyRecord())
        #expect(book.research.editors == "Smith, Jane; Jones, Robert")
    }


    @Test func incompleteLegacyRecordDoesNotDiscardEditionCreator() {
        let edition = ExtractedMetadata(author: "Van Puyvelde, Damien; Brantly, Aaron")
        let legacy = ExtractedMetadata(author: "Brantly, Aaron")

        #expect(edition.mergingCatalogRecord(legacy).author == "Van Puyvelde, Damien; Brantly, Aaron")
    }

    @Test func editedByLinePlacesMultipleNamesInEditors() {
        let metadata = BookMetadataService.parseOpeningPages("""
        US National Cybersecurity
        Edited by
        Damien Van Puyvelde and Aaron Brantly
        ISBN 978-0-367-15067-9
        """)

        #expect(metadata.editors == "Van Puyvelde, Damien; Brantly, Aaron")
        #expect(metadata.author == nil)
    }

    @Test func catalogingDescriptionSuppliesPublicationPlaces() {
        let metadata = BookMetadataService.parseOpeningPages("""
        Library of Congress Cataloging in Publication Data
        Description: Abingdon, Oxon ; New York, NY : Routledge, 2017. |
        ISBN 978-0-367-15067-9
        """)

        #expect(metadata.publicationPlace == "Abingdon, Oxon; New York, NY")
    }

    @Test func unionsPartialAuthorListsFromCatalogs() {
        let first = ExtractedMetadata(author: "Smith, Jane")
        let second = ExtractedMetadata(author: "Smith, Jane; Jones, Robert")

        #expect(first.mergingCatalogRecord(second).author == "Smith, Jane; Jones, Robert")
    }

    @Test func categorySuggestionOnlyAppliesWhenRequestedAndTagsAreMerged() {
        let metadata = ExtractedMetadata(
            title: "Research Methods", keywords: ["Political science", "Case studies"],
            suggestedCategory: .academic
        )
        var existing = ReferenceImporter.emptyRecord()
        existing.category = .reference
        existing.tags = ["Course reading"]

        let refreshed = metadata.applying(to: existing)
        #expect(refreshed.category == .reference)
        #expect(refreshed.tags == ["Course reading", "Political science", "Case studies"])

        let imported = metadata.applying(to: ReferenceImporter.emptyRecord(), applyCategorySuggestion: true)
        #expect(imported.category == .academic)
    }
}

@Suite("Identifiers and metadata filling")
struct MetadataRetrievalTests {
    @Test func detectsEachIdentifierForm() {
        let text = """
        https://doi.org/10.1038/nature14539
        doi:10.1000/xyz123.
        PMID: 9500320
        https://pubmed.ncbi.nlm.nih.gov/31452104/
        arXiv:1706.03762v7
        https://arxiv.org/abs/hep-th/9901001
        2103.00020
        978-0-262-03561-3, 0262035618
        """
        #expect(ReferenceIdentifier.detect(in: text) == [
            .doi("10.1038/nature14539"), .doi("10.1000/xyz123"), .pmid("9500320"), .pmid("31452104"),
            .arxiv("1706.03762v7"), .arxiv("hep-th/9901001"), .arxiv("2103.00020"),
            .isbn("9780262035613"), .isbn("0262035618"),
        ])
    }

    @Test func pdfTextNeedsArxivContext() {
        #expect(ReferenceIdentifier.arxivID(in: "Total 2103.00020 participants", requireContext: true) == nil)
        #expect(ReferenceIdentifier.arxivID(in: "arXiv:2103.00020v2 [cs.CV] 26 Feb 2021", requireContext: true) == "2103.00020v2")
    }

    @Test func pubMedFormats() {
        #expect(MetadataRetrieval.pubMedDate("1998 Feb 28") == "1998-02-28")
        #expect(MetadataRetrieval.pubMedDate("2021 Mar") == "2021-03")
        #expect(MetadataRetrieval.expandPageRange("637-41") == "637–641")
        #expect(MetadataRetrieval.expandPageRange("1199-201") == "1199–1201")
        #expect(MetadataRetrieval.expandPageRange("e1234") == "e1234")
    }

    @Test func fillReplacesPlaceholdersButKeepsUserValues() {
        var imported = Book(title: "scan_0042", author: "Unknown author", format: .pdf,
                            filePath: "/library/scan_0042.pdf", fileSize: 1, addedDate: Date())
        imported.research.notes = "My notes"
        imported.research.volume = "99"
        var online = ReferenceImporter.emptyRecord()
        online.title = "Deep learning"
        online.author = "LeCun, Yann"
        online.research.kind = .article
        online.research.container = "Nature"
        online.research.volume = "521"
        let filled = MetadataRetrieval.fill(imported, from: online)
        #expect(filled.title == "Deep learning" && filled.author == "LeCun, Yann")
        #expect(filled.research.kind == .article && filled.research.container == "Nature")
        #expect(filled.research.volume == "99", "A value the user entered is kept")
        #expect(filled.research.notes == "My notes")

        var edited = imported
        edited.title = "My own title"
        edited.research.kind = .report
        let kept = MetadataRetrieval.fill(edited, from: online)
        #expect(kept.title == "My own title" && kept.research.kind == .report)
    }
}
