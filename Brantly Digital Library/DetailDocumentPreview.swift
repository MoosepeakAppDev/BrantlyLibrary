import PDFKit
#if os(macOS)
import QuickLookUI
#endif
import SwiftUI

struct DetailDocumentPreview: View {
    let book: Book
    @State private var pdfScale: CGFloat = 1.0

    var body: some View {
        if book.hasFile, book.format == .pdf {
            GroupBox("Document preview") {
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Button("Zoom out", systemImage: "minus.magnifyingglass") {
                            pdfScale = max(0.25, (pdfScale == 0 ? 1.0 : pdfScale) - 0.25)
                        }
                        .labelStyle(.iconOnly)
                        .disabled(pdfScale == 0.25)

                        Menu {
                            Button("Fit to pane") { pdfScale = 0 }
                            Divider()
                            ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 4.0, 5.0], id: \.self) { scale in
                                Button("\(Int(scale * 100))%") { pdfScale = scale }
                            }
                        } label: {
                            Text(pdfScale == 0 ? "Fit" : "\(Int(pdfScale * 100))%")
                                .monospacedDigit()
                                .frame(minWidth: 48)
                        }
                        #if os(macOS)
                        .menuStyle(.borderlessButton)
                        #endif
                        .fixedSize()

                        Button("Zoom in", systemImage: "plus.magnifyingglass") {
                            pdfScale = min(5.0, (pdfScale == 0 ? 1.0 : pdfScale) + 0.25)
                        }
                        .labelStyle(.iconOnly)
                        .disabled(pdfScale == 5.0)
                        Spacer()
                        Button("Actual size") { pdfScale = 1.0 }
                            .disabled(pdfScale == 1.0)
                    }
                    .padding(.horizontal, 4)

                    InlinePDFPreview(url: URL(fileURLWithPath: book.filePath), scale: pdfScale)
                        .frame(minHeight: 300, maxHeight: .infinity)
                }
            }
        } else if book.hasFile, [.epub, .kepub].contains(book.format) {
            GroupBox("Document preview") {
                InlineQuickLookPreview(url: URL(fileURLWithPath: book.filePath))
                    .frame(minHeight: 300, maxHeight: .infinity)
            }
        }
    }
}

private struct InlinePDFPreview {
    let url: URL
    let scale: CGFloat

    func makePDFView() -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        #if os(macOS)
        view.backgroundColor = .textBackgroundColor
        #else
        view.backgroundColor = .systemBackground
        #endif
        view.document = PDFDocument(url: url)
        view.minScaleFactor = 0.2
        view.maxScaleFactor = 5.0
        applyScale(to: view)
        return view
    }

    func update(_ view: PDFView) {
        if view.document?.documentURL != url {
            view.document = PDFDocument(url: url)
        }
        applyScale(to: view)
    }

    private func applyScale(to view: PDFView) {
        if scale == 0 {
            view.autoScales = true
        } else {
            view.autoScales = false
            view.scaleFactor = min(max(scale, view.minScaleFactor), view.maxScaleFactor)
        }
    }
}

#if os(macOS)
extension InlinePDFPreview: NSViewRepresentable {
    func makeNSView(context: Context) -> PDFView { makePDFView() }
    func updateNSView(_ view: PDFView, context: Context) { update(view) }
}
#else
extension InlinePDFPreview: UIViewRepresentable {
    func makeUIView(context: Context) -> PDFView { makePDFView() }
    func updateUIView(_ view: PDFView, context: Context) { update(view) }
}
#endif

#if os(macOS)
private struct InlineQuickLookPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        if let preview = QLPreviewView(frame: .zero, style: .normal) {
            preview.previewItem = url as NSURL
            preview.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(preview)
            NSLayoutConstraint.activate([
                preview.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                preview.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                preview.topAnchor.constraint(equalTo: container.topAnchor),
                preview.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
        } else {
            let message = NSTextField(labelWithString: "A preview is not available for this EPUB on this Mac.")
            message.alignment = .center
            message.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(message)
            NSLayoutConstraint.activate([
                message.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                message.centerYAnchor.constraint(equalTo: container.centerYAnchor)
            ])
        }
        return container
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view.subviews.first { $0 is QLPreviewView } as? QLPreviewView)?.previewItem = url as NSURL
    }
}
#else
/// iPadOS Quick Look cannot preview EPUB files, so point to the reader instead.
private struct InlineQuickLookPreview: View {
    let url: URL

    var body: some View {
        ContentUnavailableView("No Preview", systemImage: "book",
                               description: Text("Open the book to read “\(url.deletingPathExtension().lastPathComponent)”."))
    }
}
#endif
