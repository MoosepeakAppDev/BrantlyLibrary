import SwiftUI

struct WatchedFolderView: View {
    @Environment(WatchedFolderManager.self) private var watcher
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var watcher = watcher
        NavigationStack {
            Form {
                Section("Folder") {
                    LabeledContent("Location", value: watcher.folderURL?.path(percentEncoded: false) ?? "Not selected")
                    HStack {
                        Button(watcher.folderURL == nil ? "Choose Folder…" : "Change Folder…") { Task { await watcher.chooseFolder() } }
                        if watcher.folderURL != nil {
                            Button("Stop Watching", role: .destructive) { watcher.stopWatching() }
                        }
                    }
                    if let error = watcher.errorMessage {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                }
                Section("New files") {
                    Toggle("Watch for new books and PDFs", isOn: $watcher.isEnabled)
                        .disabled(watcher.folderURL == nil)
                    Picker("When files arrive", selection: $watcher.importMode) {
                        ForEach(WatchedFolderManager.ImportMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Text(watcher.importMode == .review
                         ? "New files are listed above your bookshelf. Review them to check ISBNs, titles, and categories and to combine formats of the same book before importing."
                         : "New files are imported right away and their metadata is filled in where possible. Formats of the same book become separate records.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Include subfolders", isOn: $watcher.includesSubfolders)
                    Text(watcher.status).font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Text("Files are copied into the library; the originals stay in the watched folder. Each file is offered once: files you import or review are remembered, even after the app restarts or a file is renamed. A file is picked up only after it has finished copying.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .padding(.horizontal, 8)
            .navigationTitle("Watched Folder")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .frame(minWidth: 540, minHeight: 420)
        }
    }
}

/// Shown above the bookshelf when the watched folder has new files waiting for review.
struct WatchedFolderPendingBar: View {
    @Environment(WatchedFolderManager.self) private var watcher
    let review: () -> Void

    var body: some View {
        if !watcher.pendingFiles.isEmpty {
            HStack(spacing: 12) {
                Image(systemName: "tray.and.arrow.down.fill").foregroundStyle(.teal)
                    .accessibilityHidden(true)
                Text("\(watcher.pendingFiles.count) new file\(watcher.pendingFiles.count == 1 ? "" : "s") in “\(watcher.folderURL?.lastPathComponent ?? "watched folder")”")
                Spacer()
                Button("Ignore") { watcher.ignorePending() }
                    .help("Don’t import these files; they won’t be offered again")
                Button("Review…", action: review)
                    .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.teal.opacity(0.12))
        }
    }
}
