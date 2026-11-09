import SwiftUI

struct ImportReviewView: View {
    @Environment(FileImporter.self) private var importer
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Import Review").font(.title2.bold())
                    Text("Review automatic metadata results for this batch.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            List(importer.reviewItems) { item in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: item.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(item.succeeded ? .green : .red)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(.headline).lineLimit(2)
                        Text(item.filename).font(.caption).foregroundStyle(.secondary)
                        Text(item.summary).font(.callout)
                    }
                    Spacer()
                }
                .padding(.vertical, 4)
            }
        }
        .padding(20)
        .frame(minWidth: 640, minHeight: 420)
    }
}
