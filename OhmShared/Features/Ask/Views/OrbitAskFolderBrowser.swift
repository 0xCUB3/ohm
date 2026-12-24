import OhmCore
import SwiftUI

/// Looks through the folders of a linked Mac for one a chat is to work in, or makes it.
struct OrbitAskFolderBrowser: View {
    // MARK: - Variables

    let onChoose: (AskFolder) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var tree: OrbitAskFolderTree
    @State private var newName = ""

    private var isFailing: Binding<Bool> {
        Binding(get: { tree.failure != nil }, set: { if !$0 { tree.failure = nil } })
    }

    // MARK: - Initializers

    init(ask: AskSessionStore, mac: BrowserAskHost, onChoose: @escaping (AskFolder) -> Void) {
        self.onChoose = onChoose
        _tree = State(initialValue: OrbitAskFolderTree(ask: ask, mac: mac))
    }

    // MARK: - Body

    var body: some View {
        OrbitAskFolderPanel(tree: tree) { path in
            Task {
                guard let folder = await tree.choose(path) else { return }
                onChoose(folder)
                dismiss()
            }
        }
        .disabled(tree.isWorking)
        .alert("New Folder", isPresented: $tree.isNaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) { newName = "" }
            Button("Create") {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                newName = ""
                Task { await tree.create(name) }
            }
            .disabled(newName.allSatisfy(\.isWhitespace))
        }
        .alert(tree.failure ?? "", isPresented: isFailing) { Button("OK") {} }
    }
}

// MARK: - Folders

/// The folders of a linked Mac as the person walks through them. What it has listed shows at once when they come back,
/// while it is read again.
@Observable
@MainActor
private final class OrbitAskFolderTree {
    // MARK: - Types

    typealias Folder = FolderListing.Folder

    enum Phase {
        case loading
        case shown(FolderListing)
        case failed(String)

        var listing: FolderListing? { if case .shown(let listing) = self { listing } else { nil } }
    }

    // MARK: - Static Variables

    /// The folders Finder has in its sidebar, which have these names on disk in every language.
    private static let favorites = [
        "Desktop": "menubar.dock.rectangle", "Documents": "doc", "Downloads": "arrow.down.circle",
    ]

    // MARK: - Variables

    let ask: AskSessionStore
    let mac: BrowserAskHost
    /// The folders gone to since the home folder, where it starts.
    var path: [Folder] = []
    var isNaming = false
    var failure: String?
    private(set) var isWorking = false
    /// The folders gone back from, the last one first to return to.
    private(set) var left: [Folder] = []
    private var phases: [Folder?: Phase] = [:]

    var current: Folder? { path.last }
    var home: FolderListing? { phase(of: nil).listing }
    var listing: FolderListing? { phase(of: current).listing }
    var favorites: [Folder] { home?.folders.filter { Self.favorites[$0.name] != nil } ?? [] }

    private var unreachable: String { String(localized: "\(mac.name) can’t be reached.") }

    // MARK: - Initializers

    init(ask: AskSessionStore, mac: BrowserAskHost) {
        self.ask = ask
        self.mac = mac
    }

    // MARK: - Actions - Looking

    func phase(of folder: Folder?) -> Phase { phases[folder] ?? .loading }

    func symbol(of folder: Folder) -> String {
        if folder.path == home?.path { return "house" }
        if home?.disks.contains(folder) == true { return "externaldrive" }
        return favorites.contains(folder) ? Self.favorites[folder.name] ?? "folder" : "folder"
    }

    /// The folders that lead to `path`, itself included, from the home folder or the disk it is on.
    func ancestors(of path: String) -> [Folder] {
        guard let home else { return [] }
        let root = ([home.path] + home.disks.map(\.path)).first { path == $0 || path.hasPrefix($0 + "/") } ?? path
        var ancestors = [Folder(path: path)]
        while let first = ancestors.first, first.path.count > root.count {
            ancestors.insert(Folder(path: (first.path as NSString).deletingLastPathComponent), at: 0)
        }
        return ancestors
    }

    func load(_ folder: Folder?) async {
        do {
            if let listing = try await send(.open(path: folder?.path)) {
                phases[folder] = .shown(listing)
            } else {
                phases[folder] = .failed(
                    folder.map { String(localized: "“\($0.name)” can’t be opened.") }
                        ?? String(localized: "Update Ohm on \(mac.name) to choose its folders here."))
            }
        } catch {
            if !Task.isCancelled, phase(of: folder).listing == nil { phases[folder] = .failed(unreachable) }
        }
    }

    func reload(_ folder: Folder?) {
        phases[folder] = nil
        Task { await load(folder) }
    }

    // MARK: - Actions - Going

    func go(to folder: Folder) {
        guard folder.path != listing?.path else { return }
        path.append(folder)
        left = []
    }

    func goBack() { left.append(path.removeLast()) }
    func goForward() { path.append(left.removeLast()) }

    // MARK: - Actions - Changing

    func create(_ name: String) async {
        guard let parent = listing?.path else { return }
        let refusal = String(localized: "“\(name)” couldn’t be created. Try another name.")
        guard let made = await perform(.create(name: name, inside: parent), refusal: refusal) else { return }
        let folder = Folder(path: made.path)
        phases[folder] = .shown(made)
        go(to: folder)
    }

    func choose(_ path: String) async -> AskFolder? {
        let refusal = String(localized: "Agents can’t work in this folder. Choose one inside it.")
        return await perform(.choose(path: path), refusal: refusal).map { AskFolder(hostID: mac.id, path: $0.path) }
    }

    private func perform(_ request: FolderBrowseRequest, refusal: String) async -> FolderListing? {
        isWorking = true
        defer { isWorking = false }
        do {
            let answer = try await send(request)
            if answer == nil { failure = refusal }
            return answer
        } catch {
            failure = unreachable
            return nil
        }
    }

    private func send(_ request: FolderBrowseRequest) async throws -> FolderListing? {
        guard let id = mac.id else { return nil }
        return try await ask.browseFolders(request, on: id)
    }
}

/// What is in one folder, while it is read and once it is, narrowed to what `query` finds.
private struct OrbitAskFolderContents<Contents: View>: View {
    let tree: OrbitAskFolderTree
    let folder: FolderListing.Folder?
    let query: String
    @ViewBuilder let contents: ([FolderListing.Folder]) -> Contents

    var body: some View {
        switch tree.phase(of: folder) {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let reason):
            ContentUnavailableView {
                Label(reason, systemImage: "folder.badge.questionmark")
            } actions: {
                Button("Try Again") { tree.reload(folder) }
            }
        case .shown(let listing):
            let found =
                query.isEmpty ? listing.folders : listing.folders.filter { $0.name.localizedStandardContains(query) }
            contents(found).overlay {
                if found.isEmpty, !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else if found.isEmpty, listing.disks.isEmpty {
                    ContentUnavailableView("No Folders Inside", systemImage: "folder")
                }
            }
        }
    }
}

#if os(macOS)
    // MARK: - Panel

    /// Laid out as the system's own Open panel, with the same keys.
    private struct OrbitAskFolderPanel: View {
        // MARK: - Variables

        @Bindable var tree: OrbitAskFolderTree
        let onChoose: (String) -> Void

        @Environment(\.dismiss) private var dismiss
        @State private var selection: String?
        @State private var query = ""
        @FocusState private var isListFocused: Bool

        /// The selected folder, or else the one that shows, where agents may work in it.
        private var chosen: String? {
            selection ?? tree.listing.flatMap { $0.isChoosable ? $0.path : nil }
        }

        private var place: Binding<String?> {
            Binding(get: { tree.current?.path ?? tree.home?.path }, set: { $0.map(open) })
        }

        // MARK: - Body

        var body: some View {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    places.frame(width: 170)
                    Divider()
                    VStack(spacing: 0) {
                        header
                        Divider()
                        OrbitAskFolderContents(tree: tree, folder: tree.current, query: query, contents: list)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        Divider()
                        pathBar
                    }
                }
                Divider()
                HStack {
                    Button("New Folder") { tree.isNaming = true }.disabled(tree.listing == nil)
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Choose") { if let chosen { onChoose(chosen) } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(chosen == nil)
                }
                .padding(16)
            }
            .frame(width: 720, height: 460)
            .task(id: tree.current) {
                await tree.load(tree.current)
                isListFocused = true
            }
            .onChange(of: tree.current) { left, _ in
                query = ""
                // Going up leaves the folder one came from selected.
                selection = left.flatMap { tree.listing?.folders.contains($0) == true ? $0.path : nil }
            }
            .onChange(of: query) { selection = nil }
        }

        private var places: some View {
            List(selection: place) {
                if let home = tree.home {
                    Section("Favorites") { ForEach([.init(path: home.path)] + tree.favorites, content: placeRow) }
                    if !home.disks.isEmpty { Section("Other Disks") { ForEach(home.disks, content: placeRow) } }
                }
            }
            .listStyle(.sidebar)
        }

        private var header: some View {
            HStack(spacing: 8) {
                HStack(spacing: 0) {
                    Button("Back", systemImage: "chevron.backward", action: tree.goBack)
                        .keyboardShortcut("[").disabled(tree.path.isEmpty)
                    Button("Forward", systemImage: "chevron.forward", action: tree.goForward)
                        .keyboardShortcut("]").disabled(tree.left.isEmpty)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.accessoryBar)
                Text(verbatim: tree.current?.name ?? tree.mac.name).font(.headline).lineLimit(1)
                Spacer(minLength: 8)
                OrbitSettingsSearchField(text: $query, onExit: { dismiss() }).frame(width: 180)
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
        }

        private var pathBar: some View {
            HStack(spacing: 0) {
                let folders = (selection ?? tree.listing?.path).map(tree.ancestors) ?? []
                ForEach(folders) { folder in
                    if folder != folders.first {
                        Image(systemName: "chevron.forward").imageScale(.small).foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    Button {
                        tree.go(to: folder)
                    } label: {
                        icon(folder)
                    }
                }
                .buttonStyle(.accessoryBar)
                Spacer(minLength: 0)
            }
            .controlSize(.small)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: 28)
        }

        // MARK: - Actions - Folders

        private func list(_ folders: [FolderListing.Folder]) -> some View {
            List(folders, selection: $selection, rowContent: icon)
                .listStyle(.inset(alternatesRowBackgrounds: !folders.isEmpty))
                .contextMenu(forSelectionType: String.self) { _ in
                } primaryAction: {
                    $0.first.map(open)
                }
                .focused($isListFocused)
                .onKeyPress(keys: [.downArrow, .rightArrow], phases: .down) { press in
                    guard let selection, press.key == .rightArrow || press.modifiers.contains(.command) else {
                        return .ignored
                    }
                    open(selection)
                    return .handled
                }
                .onKeyPress(keys: [.upArrow, .leftArrow, .delete, "\u{7F}"], phases: .down) { press in
                    guard press.key != .upArrow || press.modifiers.contains(.command) else { return .ignored }
                    goUp()
                    return .handled
                }
        }

        private func placeRow(_ folder: FolderListing.Folder) -> some View {
            Label(folder.name, systemImage: tree.symbol(of: folder))
        }

        private func icon(_ folder: FolderListing.Folder) -> some View {
            Label {
                Text(verbatim: folder.name)
            } icon: {
                Image(nsImage: NSWorkspace.shared.icon(for: .folder)).resizable().frame(width: 16, height: 16)
            }
        }

        private func open(_ path: String) { tree.go(to: FolderListing.Folder(path: path)) }

        private func goUp() {
            guard let path = tree.listing?.path, let parent = tree.ancestors(of: path).dropLast().last else { return }
            tree.go(to: parent)
        }
    }
#else
    // MARK: - Panel

    /// Laid out as Files is, where each folder slides in over the one it is in.
    private struct OrbitAskFolderPanel: View {
        @Bindable var tree: OrbitAskFolderTree
        let onChoose: (String) -> Void

        var body: some View {
            NavigationStack(path: $tree.path) {
                OrbitAskFolderLevel(tree: tree, folder: nil, onChoose: onChoose)
                    .navigationDestination(for: FolderListing.Folder.self) {
                        OrbitAskFolderLevel(tree: tree, folder: $0, onChoose: onChoose)
                    }
            }
        }
    }

    private struct OrbitAskFolderLevel: View {
        // MARK: - Variables

        let tree: OrbitAskFolderTree
        let folder: FolderListing.Folder?
        let onChoose: (String) -> Void

        @Environment(\.dismiss) private var dismiss
        @State private var query = ""

        // MARK: - Body

        var body: some View {
            let listing = tree.phase(of: folder).listing
            OrbitAskFolderContents(tree: tree, folder: folder, query: query) { found in
                List {
                    if folder == nil, query.isEmpty {
                        section("Favorites", tree.favorites)
                        section("Folders", found.filter { !tree.favorites.contains($0) })
                        section("Other Disks", listing?.disks ?? [])
                    } else {
                        ForEach(found, content: row)
                    }
                }
                .listStyle(.insetGrouped)
                .refreshable { await tree.load(folder) }
            }
            .searchable(text: $query)
            .navigationTitle(folder?.name ?? tree.mac.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if folder == nil {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("New Folder", systemImage: "folder.badge.plus") { tree.isNaming = true }
                        .disabled(listing == nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Choose") { if let listing { onChoose(listing.path) } }
                        .disabled(listing?.isChoosable != true)
                }
            }
            .task { await tree.load(folder) }
        }

        // MARK: - Actions - Folders

        @ViewBuilder
        private func section(_ title: LocalizedStringKey, _ folders: [FolderListing.Folder]) -> some View {
            if !folders.isEmpty { Section(title) { ForEach(folders, content: row) } }
        }

        private func row(_ folder: FolderListing.Folder) -> some View {
            NavigationLink(value: folder) {
                Label(folder.name, systemImage: tree.symbol(of: folder)).symbolVariant(.fill)
            }
        }
    }
#endif
