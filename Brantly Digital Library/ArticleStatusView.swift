import SwiftUI

struct ArticleStatusView: View {
    @Environment(LibraryManager.self) private var library
    @Environment(\.dismiss) private var dismiss
    let book: Book
    @AppStorage("unpaywallEmail") private var email = ""
    @State private var isChecking = false
    @State private var message = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Reference") {
                    LabeledContent("Title", value: book.title)
                    LabeledContent("DOI", value: book.research.doi)
                }
                Section("Unpaywall") {
                    TextField("Email address", text: $email)
                        .textContentType(.emailAddress)
                    Text("Unpaywall requires an email address for API access. It is sent only with Unpaywall requests.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !book.research.retractionNotice.isEmpty {
                    Section("Retraction alert") {
                        Label(book.research.retractionNotice, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
                if let url = URL(string: book.research.openAccessPDF), !book.research.openAccessPDF.isEmpty {
                    Section("Open access") { Link("Open available PDF", destination: url) }
                }
                if !book.research.statusChecked.isEmpty {
                    LabeledContent("Last checked", value: book.research.statusChecked)
                }
                if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
            }
            .formStyle(.grouped)
            .padding(.horizontal, 8)
            .navigationTitle("Article status")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Check Now") { Task { await check() } }
                        .disabled(isChecking || CrossrefService.normalizedDOI(book.research.doi) == nil)
                }
            }
            .overlay { if isChecking { ProgressView("Checking Crossref and Unpaywall…") } }
            .frame(minWidth: 480, minHeight: 380)
        }
    }

    @MainActor
    private func check() async {
        isChecking = true
        defer { isChecking = false }
        do {
            let status = try await ArticleStatusService.check(doi: book.research.doi, unpaywallEmail: email)
            var updated = book
            updated.research.retractionNotice = status.retractionNotice
            updated.research.openAccessPDF = status.openAccessPDF?.absoluteString ?? ""
            updated.research.statusChecked = Date.now.formatted(date: .abbreviated, time: .shortened)
            library.updateBook(updated)
            message = status.retractionNotice.isEmpty && status.openAccessPDF == nil
                ? "No retraction or open-access PDF was found."
                : "Article status updated."
        } catch { message = error.localizedDescription }
    }
}
