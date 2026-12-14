import SwiftUI
import PDFKit

/// The page color for reading, shared by the PDF and EPUB readers and remembered between launches.
nonisolated enum ReadingPaper: String, CaseIterable, Identifiable {
    case white = "White"
    case warm = "Warm"
    case gray = "Gray"
    case dark = "Dark"

    static let storageKey = "readingPaper"

    var id: Self { self }

    /// Read on PDFKit's drawing threads as well as the main thread; UserDefaults is safe for both.
    static var current: ReadingPaper {
        ReadingPaper(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .white
    }

    /// EPUB page color.
    var background: String {
        switch self {
        case .white: "#ffffff"
        case .warm: "#f4ecd8"
        case .gray: "#ecebe7"
        case .dark: "#1c1c1e"
        }
    }

    /// EPUB text color.
    var foreground: String {
        switch self {
        case .white: "#202124"
        case .warm: "#433422"
        case .gray: "#2b2b2b"
        case .dark: "#e8e8ed"
        }
    }

    /// Multiplied over PDF pages, so white paper takes the tone while dark text stays dark.
    /// PDFs cannot simply be shown light-on-dark without inverting their photos and figures,
    /// so Dark dims the page instead.
    var pdfTint: (red: CGFloat, green: CGFloat, blue: CGFloat)? {
        switch self {
        case .white: nil
        case .warm: (0.957, 0.925, 0.847)
        case .gray: (0.925, 0.922, 0.906)
        case .dark: (0.55, 0.54, 0.52)
        }
    }

    var summary: String {
        switch self {
        case .white: "Pages as the file shows them."
        case .warm: "A soft paper tone that reduces glare."
        case .gray: "A neutral light gray."
        case .dark: "Light text on dark pages for EPUBs; PDF pages are dimmed rather than inverted, so images keep their colors."
        }
    }
}

/// A PDF page drawn in the reading paper color. Only what is shown changes; the file and its
/// saved annotations are untouched.
nonisolated final class ReadingPaperPDFPage: PDFPage {
    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        super.draw(with: box, to: context)
        guard let tint = ReadingPaper.current.pdfTint else { return }
        context.saveGState()
        transform(context, for: box)
        context.setBlendMode(.multiply)
        context.setFillColor(red: tint.red, green: tint.green, blue: tint.blue, alpha: 1)
        context.fill(bounds(for: box))
        context.restoreGState()
    }
}

/// Makes reader documents create `ReadingPaperPDFPage`s. PDFDocument holds its delegate weakly,
/// so one shared instance serves every document.
nonisolated final class ReadingPaperPageProvider: NSObject, PDFDocumentDelegate {
    static let shared = ReadingPaperPageProvider()

    func classForPage() -> AnyClass { ReadingPaperPDFPage.self }

    /// A document for reading, drawn in the chosen paper color.
    static func document(data: Data) -> PDFDocument? {
        let document = PDFDocument(data: data)
        document?.delegate = shared
        return document
    }
}

/// Chooses the reading paper from a reader's toolbar.
struct ReadingPaperMenu: View {
    @AppStorage(ReadingPaper.storageKey) private var paper = ReadingPaper.white

    var body: some View {
        Menu {
            Picker("Paper", selection: $paper) {
                ForEach(ReadingPaper.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Paper", systemImage: "circle.lefthalf.filled")
        }
        .help("Page color: \(paper.rawValue)")
    }
}
