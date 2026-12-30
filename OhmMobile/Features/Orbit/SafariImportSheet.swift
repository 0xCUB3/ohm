import SwiftUI
import UniformTypeIdentifiers

/// Setup and General settings both import into the window that opened the picker.
struct SafariImportSheet: View {
    // MARK: - Variables

    let browser: BrowserStore
    let onImported: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var choosesFile = false
    @State private var isImporting = false
    @State private var failure: String?

    // MARK: - Body

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label(
                        "Open **Settings → Apps → Safari → Export** and save the export to Files.",
                        systemImage: "1.circle")
                    Label(
                        "Tap **Choose Safari Export…** and select the .zip or Bookmarks.html file.",
                        systemImage: "2.circle")
                }
                Section {
                    Button {
                        choosesFile = true
                    } label: {
                        if isImporting {
                            ProgressView().frame(maxWidth: .infinity)
                        } else {
                            Text("Choose Safari Export…").frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isImporting)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                } footer: {
                    if let failure { Text(verbatim: failure).foregroundStyle(OhmStatusTone.danger.color) }
                }
            }
            .navigationTitle("Import from Safari")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }.disabled(isImporting)
                }
            }
            .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.zip, .html]) { result in
                do {
                    let url = try result.get()
                    isImporting = true
                    failure = nil
                    Task { await importFile(url) }
                } catch {
                    failure = error.localizedDescription
                }
            }
        }
        .interactiveDismissDisabled(isImporting)
        .presentationDetents([.medium, .large])
    }

    // MARK: - Actions - Importing

    private func importFile(_ url: URL) async {
        defer { isImporting = false }
        let core = browser.core
        let workspaceID = browser.family.workspaceID
        let windowID = browser.windowID
        do {
            let imported = try await Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try core.query(ReadSafariExport(path: url.path))
            }.value
            try core.send(
                ImportSpaces(workspaceID: workspaceID, windowID: windowID, spaces: imported.spaces.map(\.seed)))
            let bookmarks = imported.spaces.reduce(0) { $0 + $1.tabs.count { $0.placement == .saved } }
            let history = imported.spaces.reduce(0) { $0 + $1.history.count }
            var counts: [String] = []
            if bookmarks > 0 {
                counts.append(
                    bookmarks == 1 ? String(localized: "1 bookmark") : String(localized: "\(bookmarks) bookmarks"))
            }
            if history > 0 {
                counts.append(
                    history == 1 ? String(localized: "1 history item") : String(localized: "\(history) history items"))
            }
            let summary = counts.formatted(.list(type: .and))
            if imported.leftOut.isEmpty {
                onImported(String(localized: "Imported \(summary)."))
            } else {
                onImported(String(localized: "Imported \(summary). Some items were left out."))
            }
            dismiss()
        } catch {
            failure = (error as? Rejection)?.explanation ?? error.localizedDescription
        }
    }
}
