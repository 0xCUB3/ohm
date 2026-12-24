import OhmCore
import SwiftUI

/// Looks through the folders of a linked Mac for one a chat is to work in, or makes it.
struct OrbitAskFolderBrowser: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let mac: BrowserAskHost
    let onChoose: (AskFolder) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var cache = OrbitAskFolderCache()

    // MARK: - Body

    var body: some View {
        NavigationStack {
            level(nil).navigationDestination(for: FolderListing.Folder.self) { level($0) }
        }
        #if os(macOS)
            .frame(width: 460, height: 520)
        #endif
    }

    private func level(_ folder: FolderListing.Folder?) -> some View {
        OrbitAskFolderLevel(
            ask: ask, mac: mac, folder: folder, cache: cache, onChoose: onChoose, onClose: { dismiss() })
    }
}

/// Caches folder listings for the lifetime of one browser sheet so revisiting a folder is instant.
@MainActor
private final class OrbitAskFolderCache {
    var listings: [String: FolderListing] = [:]
}

/// What is in one folder, or where to start.
private struct OrbitAskFolderLevel: View {
    // MARK: - Types

    private enum Phase {
        case loading
        case shown(FolderListing)
        case failed(String)
    }

    // MARK: - Variables

    let ask: AskSessionStore
    let mac: BrowserAskHost
    let folder: FolderListing.Folder?
    let cache: OrbitAskFolderCache
    let onChoose: (AskFolder) -> Void
    /// Closes the sheet, where a level's own dismissal only goes back.
    let onClose: () -> Void

    @State private var phase = Phase.loading
    @State private var query = ""
    @State private var newName = ""
    @State private var isNaming = false
    @State private var isWorking = false
    @State private var failure: String?
    @State private var made: FolderListing.Folder?

    private var listing: FolderListing? {
        if case .shown(let listing) = phase { listing } else { nil }
    }

    private var isFailing: Binding<Bool> {
        Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
    }

    // MARK: - Body

    var body: some View {
        content
            .navigationTitle(folder?.name ?? mac.name)
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { onClose() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("New Folder", systemImage: "folder.badge.plus") {
                        newName = ""
                        isNaming = true
                    }
                    .disabled(listing == nil || isWorking)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Choose", action: choose).disabled(listing?.isChoosable != true || isWorking)
                }
            }
            .alert("New Folder", isPresented: $isNaming) {
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Create", action: create).disabled(newName.allSatisfy(\.isWhitespace))
            }
            .alert(failure ?? "", isPresented: isFailing) { Button("OK") {} }
            .navigationDestination(item: $made) {
                OrbitAskFolderLevel(
                    ask: ask, mac: mac, folder: $0, cache: cache, onChoose: onChoose, onClose: onClose)
            }
            // Coming back to a folder shows what was made in it since.
            .task { await load() }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let reason):
            ContentUnavailableView {
                Label(reason, systemImage: "folder.badge.questionmark")
            } actions: {
                Button("Try Again") {
                    phase = .loading
                    Task { await load() }
                }
            }
        case .shown(let listing):
            let shown =
                query.isEmpty ? listing.folders : listing.folders.filter { $0.name.localizedStandardContains(query) }
            List {
                Section { rows(shown, symbol: "folder") }
                if !listing.disks.isEmpty, query.isEmpty {
                    Section("Other Disks") { rows(listing.disks, symbol: "externaldrive") }
                }
            }
            .overlay {
                if shown.isEmpty, !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else if listing.folders.isEmpty, listing.disks.isEmpty {
                    ContentUnavailableView("No Folders Inside", systemImage: "folder")
                }
            }
            .searchable(text: $query)
        }
    }

    private func rows(_ folders: [FolderListing.Folder], symbol: String) -> some View {
        ForEach(folders) { folder in
            NavigationLink(value: folder) { Label(folder.name, systemImage: symbol) }
        }
    }

    // MARK: - Actions

    private var unreachable: String { String(localized: "\(mac.name) can’t be reached.") }

    private func run(_ request: FolderBrowseRequest) async throws -> FolderListing? {
        guard let id = mac.id else { return nil }
        return try await ask.browseFolders(request, on: id)
    }

    private func load() async {
        let key = folder?.path ?? ""
        if let cached = cache.listings[key] {
            phase = .shown(cached)
        }
        do {
            if let listing = try await run(.open(path: folder?.path)) {
                cache.listings[key] = listing
                phase = .shown(listing)
            } else if listing == nil {
                phase = .failed(
                    folder.map { String(localized: "“\($0.name)” can’t be opened.") }
                        ?? String(localized: "Update Ohm on \(mac.name) to choose its folders here."))
            }
        } catch {
            if !Task.isCancelled, listing == nil { phase = .failed(unreachable) }
        }
    }

    private func create() {
        guard let parent = listing?.path else { return }
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        perform(.create(name: name, inside: parent)) { answer in
            guard let answer else {
                failure = String(localized: "“\(name)” couldn’t be created. Try another name.")
                return
            }
            made = FolderListing.Folder(path: answer.path)
        }
    }

    private func choose() {
        guard let path = listing?.path else { return }
        perform(.choose(path: path)) { answer in
            guard let answer else {
                failure = String(localized: "Agents can’t work in this folder. Choose one inside it.")
                return
            }
            onChoose(AskFolder(hostID: mac.id, path: answer.path))
            onClose()
        }
    }

    private func perform(_ request: FolderBrowseRequest, then finish: @escaping (FolderListing?) -> Void) {
        isWorking = true
        Task {
            do { finish(try await run(request)) } catch { failure = unreachable }
            isWorking = false
        }
    }
}
