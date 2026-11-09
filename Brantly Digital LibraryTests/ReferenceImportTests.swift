import Foundation
import Testing
@testable import Brantly_Digital_Library

@Suite("RIS and BibTeX parsing")
struct ReferenceParsingTests {
    @Test func risArticleWithWrappedAbstractAndAttachment() throws {
        let ris = """
        TY  - JOUR
        TI  - Transformational leadership
        AU  - Doe, Jane M.
        AU  - Smith, Jean-Paul
        T2  - Leadership Quarterly
        PY  - 2021/03/05/
        SP  - 101
        EP  - 120
        DO  - https://doi.org/10.1016/j.leaqua.2020.101
        SN  - 1048-9843
        KW  - teams
        AB  - First line
          second line.
        L1  - files/12/Doe2021.pdf
        ER  - 
        """
        let reference = try #require(ReferenceImporter.parseRIS(ris).first)
        let book = reference.book
        #expect(book.research.kind == .article && !book.hasFile)
        #expect(book.author == "Doe, Jane M.; Smith, Jean-Paul")
        #expect(book.publicationDateText == "2021-03-05")
        #expect(book.research.pages == "101–120")
        #expect(book.research.doi == "10.1016/j.leaqua.2020.101")
        #expect(book.research.issn == "1048-9843")
        #expect(book.description == "First line second line.")
        #expect(reference.fileLinks == ["files/12/Doe2021.pdf"])
    }

    @Test func risChapterEditorsAndISBN() throws {
        let ris = "TY  - CHAP\nTI  - Followership\nAU  - Roe, Richard\nA2  - Day, David V.\nT2  - Handbook\nSN  - 978-0-19-975561-5\nER  - \n"
        let book = try #require(ReferenceImporter.parseRIS(ris).first?.book)
        #expect(book.research.kind == .chapter && book.research.editors == "Day, David V.")
        #expect(book.isbn == "9780199755615" && book.research.container == "Handbook")
    }

    @Test func bibtexEntryWithLaTeXNamesAndFile() throws {
        let bib = #"""
        @article{doe2021,
          title = {{Leadership} in {M}\"{u}nchen \& beyond},
          author = {Doe, Jane and Jean-Paul Smith and {World Health Organization}},
          journaltitle = {Leadership Quarterly}, date = {2021-03},
          volume = 32, pages = {101--120},
          keywords = {leadership, teams},
          file = {Full Text PDF:files/12/Doe2021.pdf:application/pdf}
        }
        """#
        let reference = try #require(ReferenceImporter.parseBibTeX(bib).first)
        let book = reference.book
        #expect(book.research.citationKey == "doe2021")
        #expect(book.title == "Leadership in München & beyond")
        #expect(book.author == "Doe, Jane; Smith, Jean-Paul; World Health Organization")
        #expect(PersonName.parse(book.author)[2].isOrganization)
        #expect(book.research.volume == "32" && book.research.pages == "101–120")
        #expect(book.tags == ["leadership", "teams"])
        #expect(reference.fileLinks == ["files/12/Doe2021.pdf"])
    }

    @Test func bibtexTypesAndArxiv() {
        let bib = """
        @inproceedings{a, title = "Paper", author = "Lee, K.", booktitle = {Proc. X}, year = 2020, month = jan}
        @misc{b, title = {Attention}, author = {Vaswani, Ashish and others}, eprint = {1706.03762}, archivePrefix = {arXiv}, year = {2017}}
        @phdthesis{c, title = {Trust}, author = {Brantly, Aaron}, school = {Virginia Tech}, year = 2016}
        @comment{ignored}
        """
        let books = ReferenceImporter.parseBibTeX(bib).map(\.book)
        #expect(books.map(\.research.kind) == [.conference, .preprint, .thesis])
        #expect(books[0].publicationDateText == "2020-01")
        #expect(books[1].research.arxivID == "1706.03762" && books[1].author == "Vaswani, Ashish")
        #expect(books[2].research.institution == "Virginia Tech")
    }

    @Test func namesAndLaTeX() {
        #expect(ReferenceImporter.normalizedName("Ludwig van Beethoven") == "van Beethoven, Ludwig")
        #expect(ReferenceImporter.normalizedName("Wakefield AJ") == "Wakefield, A. J.")
        #expect(ReferenceImporter.decodeLaTeX(#"Garc{\'\i}a Mu\~{n}oz Dvo\v{r}\'ak \LaTeX"#) == #"García Muñoz Dvořák \LaTeX"#)
    }

    @Test func combinedRISAuthorFieldIsSeparatedWithoutBreakingInvertedNames() throws {
        let ris = """
        TY  - BOOK
        TI  - Shared Authorship
        AU  - Doe, Jane and Smith, John; World Health Organization
        ER  -
        """
        let book = try #require(ReferenceImporter.parseRIS(ris).first?.book)
        #expect(book.author == "Doe, Jane; Smith, John; World Health Organization")
    }

}

@MainActor
@Suite("Reference import")
struct ReferenceImportServiceTests {
    @Test func zoteroFolderImportAttachesFilesAndSkipsDuplicates() async throws {
        let library = try TestLibrary()
        try library.add("Already here") { $0.research.doi = "10.1000/existing" }
        // A Zotero "Export Files" folder: export.ris plus files/<id>/name.pdf.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ZoteroExport-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("files/1"), withIntermediateDirectories: true)
        try Data("%PDF-1.4".utf8).write(to: folder.appendingPathComponent("files/1/paper.pdf"))
        let ris = """
        TY  - JOUR\nTI  - With PDF\nAU  - Doe, Jane\nDO  - 10.1000/new\nL1  - files/1/paper.pdf\nER  - \n
        TY  - JOUR\nTI  - Missing PDF\nAU  - Roe, R\nL1  - files/9/gone.pdf\nER  - \n
        TY  - JOUR\nTI  - Duplicate\nDO  - 10.1000/EXISTING\nER  - \n
        TY  - BOOK\nTI  - Reference only\nAU  - Lee, K\nER  - \n
        """
        try Data(ris.utf8).write(to: folder.appendingPathComponent("export.ris"))

        let summary = try await ReferenceImportService.importReferences(from: folder, into: library.manager)
        #expect(summary.imported == 3 && summary.withFiles == 1 && summary.missingFiles == 1)
        #expect(summary.duplicates == ["Duplicate"])
        let reopened = library.reopened()
        #expect(reopened.books.count == 4)
        let attached = try #require(reopened.books.first { $0.title == "With PDF" })
        #expect(attached.hasFile && FileManager.default.fileExists(atPath: attached.filePath))
        #expect(reopened.books.first { $0.title == "Reference only" }?.hasFile == false)

        // Importing the same export again adds nothing.
        let again = try await ReferenceImportService.importReferences(from: folder, into: library.manager)
        #expect(again.imported == 0 && again.duplicates.count == 4)
    }

    @Test func readCubeFolderMatchesUnlinkedPDFsAndKeepsOrphans() async throws {
        let library = try TestLibrary()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ReadCubeExport-" + UUID().uuidString)
        let deep = folder.appendingPathComponent("Library/Downloaded/Articles/2024")
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        try Data("%PDF-1.4".utf8).write(to: deep.appendingPathComponent("Transformational Leadership in Distributed Teams.pdf"))
        try Data("%PDF-1.4".utf8).write(to: deep.appendingPathComponent("Unmatched Appendix.pdf"))
        let ris = """
        TY  - JOUR
        TI  - Transformational Leadership in Distributed Teams
        AU  - Doe, Jane
        PY  - 2024
        ER  -
        """
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(ris.utf8).write(to: folder.appendingPathComponent("readcube.ris"))

        let summary = try await ReferenceImportService.importReferences(from: folder, into: library.manager)
        #expect(summary.imported == 2)
        #expect(summary.withFiles == 1)
        let reopened = library.reopened()
        #expect(reopened.books.first { $0.title == "Transformational Leadership in Distributed Teams" }?.hasFile == true)
        #expect(reopened.books.first { $0.title == "Unmatched Appendix" }?.hasFile == true)
    }
}
