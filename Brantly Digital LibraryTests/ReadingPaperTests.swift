import Foundation
import PDFKit
import Testing
@testable import Brantly_Digital_Library

@Suite("Reading paper")
struct ReadingPaperTests {
    /// A one-page PDF made in memory.
    private func pdfData() throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    @Test func readerDocumentsDrawTintedPages() throws {
        let document = try #require(ReadingPaperPageProvider.document(data: try pdfData()))
        #expect(document.page(at: 0) is ReadingPaperPDFPage)
    }

    @Test func tintedPageDrawsInThePaperColor() throws {
        let document = try #require(ReadingPaperPageProvider.document(data: try pdfData()))
        let page = try #require(document.page(at: 0))
        let previous = UserDefaults.standard.string(forKey: ReadingPaper.storageKey)
        defer { UserDefaults.standard.set(previous, forKey: ReadingPaper.storageKey) }
        UserDefaults.standard.set(ReadingPaper.warm.rawValue, forKey: ReadingPaper.storageKey)

        // Render the page into a bitmap through the same drawing method PDFView uses.
        let size = 20
        let context = try #require(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        context.scaleBy(x: CGFloat(size) / 200, y: CGFloat(size) / 200)
        page.draw(with: .mediaBox, to: context)
        let pixel = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let center = (size / 2 * size + size / 2) * 4
        #expect(abs(Int(pixel[center]) - 244) <= 2)
        #expect(abs(Int(pixel[center + 2]) - 216) <= 2)
    }

    @Test func unknownStoredValuesFallBackToWhite() {
        #expect(ReadingPaper(rawValue: "Sepia") == nil)
        #expect(ReadingPaper.white.pdfTint == nil)
        #expect(ReadingPaper.allCases.allSatisfy { !$0.background.isEmpty && !$0.foreground.isEmpty })
    }
}
