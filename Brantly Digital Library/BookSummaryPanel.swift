import SwiftUI

/// The top of the book detail pane: everything about the selected reference in one place,
/// with its attached file and the buttons to read, download, or share it.
struct BookSummaryPanel: View {
    @Environment(LibraryManager.self) private var library
    let book: Book
    /// Opens the attached file in the reader.
    let open: () -> Void
    /// Asks for a file to attach when the reference has none.
    let attach: () -> Void

    @State private var abstractExpanded = false
    @State private var isDownloaded = true
    @State private var isDownloading = false
    @State private var downloadError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !book.research.container.isEmpty {
                Text(book.research.container.uppercased())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(book.title)
                .font(.title2.weight(.semibold))
                .textSelection(.enabled)
            if !book.author.isEmpty {
                Text(book.author)
                    .foregroundStyle(.teal)
                    .textSelection(.enabled)
            }
            abstract
            HStack(spacing: 14) {
                StarRatingControl(rating: Binding(
                    get: { book.rating ?? 0 },
                    set: { value in
                        var updated = book
                        updated.rating = value
                        library.updateBook(updated)
                    }
                ))
                BookFlagPicker(flag: Binding(
                    get: { book.flag },
                    set: { value in
                        var updated = book
                        updated.flag = value
                        library.updateBook(updated)
                    }
                ))
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    chipSection("TAGS", book.tags)
                    chipSection("COLLECTIONS", book.research.projects.keys.sorted())
                    chipSection("IDENTIFIERS", identifiers)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ResearchCover(book: book, height: 190)
                    .frame(width: 130)
            }
            fileSection
        }
        .task(id: book.id) {
            isDownloaded = !book.hasFile || CloudFile.isLocal(URL(fileURLWithPath: book.filePath))
            downloadError = nil
        }
    }

    // MARK: Abstract

    @ViewBuilder
    private var abstract: some View {
        if let text = book.description, !text.isEmpty {
            VStack(alignment: .trailing, spacing: 2) {
                Text(text)
                    .lineLimit(abstractExpanded ? nil : 4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(abstractExpanded ? "less" : "more") { abstractExpanded.toggle() }
                    .linkButtonStyle()
                    .font(.caption)
            }
        }
    }

    // MARK: Chips

    private var identifiers: [String] {
        var values: [String] = []
        if !book.research.doi.isEmpty { values.append("doi: " + book.research.doi) }
        if let isbn = book.isbn, !isbn.isEmpty { values.append("isbn: " + isbn) }
        if !book.research.pmid.isEmpty { values.append("pmid: " + book.research.pmid) }
        if !book.research.arxivID.isEmpty { values.append("arXiv: " + book.research.arxivID) }
        return values
    }

    @ViewBuilder
    private func chipSection(_ title: String, _ values: [String]) -> some View {
        if !values.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                FlowLayout(spacing: 6) {
                    ForEach(values, id: \.self) { value in
                        Text(value)
                            .font(.caption)
                            .lineLimit(1)
                            .textSelection(.enabled)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                    }
                }
            }
        }
    }

    // MARK: Attached file

    @ViewBuilder
    private var fileSection: some View {
        if book.hasFile {
            VStack(alignment: .leading, spacing: 8) {
                Label("\(book.format.rawValue) attached · \(ByteCountFormatter.string(fromByteCount: book.fileSize, countStyle: .file))",
                      systemImage: "paperclip")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button(action: open) {
                    Label("View \(book.format.rawValue)", systemImage: "eye")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                if !isDownloaded {
                    Button(action: download) {
                        HStack(spacing: 10) {
                            if isDownloading { ProgressView().controlSize(.small) }
                            else { Image(systemName: "icloud.and.arrow.down") }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(isDownloading ? "Downloading…" : "Download").fontWeight(.semibold)
                                Text("Download from cloud").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(isDownloading)
                }
                if let downloadError {
                    Text(downloadError).font(.caption).foregroundStyle(.red)
                }
                ShareLink(item: URL(fileURLWithPath: book.filePath)) {
                    Label("Share file", systemImage: "square.and.arrow.up")
                }
                .font(.callout)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Button("Attach file…", systemImage: "paperclip", action: attach)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                Text("This reference has no file yet. Attach a PDF or e-book to read and annotate it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func download() {
        let url = URL(fileURLWithPath: book.filePath)
        isDownloading = true
        downloadError = nil
        Task {
            do {
                try await CloudFile.ensureLocal(url)
                isDownloaded = CloudFile.isLocal(url)
            } catch {
                downloadError = "Could not download this file: \(error.localizedDescription)"
            }
            isDownloading = false
        }
    }
}

/// Lays out views in rows that wrap, such as tags.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(width: bounds.width, subviews: subviews)
        for (index, origin) in result.origins.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, origins: [CGPoint]) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + rowHeight), origins)
    }
}
