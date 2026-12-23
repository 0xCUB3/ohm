import SwiftUI

/// Where a chat works: the folders chats used last, on every Mac that runs Ask, and a search that also finds any other
/// on this one.
struct OrbitAskFolderPicker: View {
    // MARK: - Types

    /// A folder found by typing. One agents can't work in leads to those inside it.
    struct Found: Equatable, Sendable {
        let path: String
        let isUsable: Bool
    }

    // MARK: - Static Variables

    #if os(macOS)
        private static let rowHeight: CGFloat = 28
    #else
        private static let rowHeight: CGFloat = 44
    #endif
    /// How many show before anything is typed, which leaves room for No Folder below them.
    private static let maximumRecents = 8

    // MARK: - Variables

    let ask: AskSessionStore
    let selected: AskFolder
    /// A chat at work stays on its Mac.
    let isRunning: Bool
    let onSelect: (AskFolder) -> Void
    /// Looks for a folder on this Mac.
    var find: ((String) async -> [Found])?
    /// Opens the system's own panel.
    var onChooseOther: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var recents: [AskFolder] = []
    @State private var query = ""
    @State private var found: [Found] = []
    @State private var highlighted: AskFolder?
    @FocusState private var isSearching: Bool

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }
    private var showsMacs: Bool { !ask.runsLocally || ask.hosts.count > 1 }
    private var selectedHost: BrowserAskHost? { ask.hosts.first { $0.id == selected.hostID } }

    private var folders: [AskFolder] {
        let selected = ask.resolved(selected)
        let used = selected.path == nil || recents.contains(selected) ? recents : [selected] + recents
        let none = ask.hosts.filter { $0.isReachable || $0.id == selected.hostID }.map { AskFolder(hostID: $0.id) }
        guard !trimmedQuery.isEmpty else { return used.prefix(Self.maximumRecents) + none }
        let words = trimmedQuery.split(separator: " ")
        let matching = (used + none).filter { folder in
            let host = ask.hosts.first { $0.id == folder.hostID }?.name ?? ""
            let text = "\(ask.name(of: folder)) \(folder.path.map(AskFolder.short) ?? "") \(folder.path ?? "") \(host)"
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
        return matching + found.map { ask.resolved(AskFolder(path: $0.path)) }.filter { !matching.contains($0) }
    }

    // MARK: - Body

    var body: some View {
        let folders = folders
        let current = highlighted(in: folders)
        VStack(spacing: 0) {
            TextField("Search folders", text: $query)
                .textFieldStyle(.plain)
                .focused($isSearching)
                .autocorrectionDisabled()
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                #endif
                .padding(.horizontal, 12)
                .frame(height: Self.rowHeight + 8)
                // The field keeps this from an earlier list, so it looks at the one that shows now.
                .onSubmit { if let folder = highlighted(in: self.folders) { choose(folder) } }
                .onKeyPress(.downArrow) { highlight(1, in: self.folders) }
                .onKeyPress(.upArrow) { highlight(-1, in: self.folders) }
                .onKeyPress(.tab) {
                    guard find != nil, let folder = highlighted(in: self.folders), folder.hostID == nil,
                        folder.path != nil
                    else { return .ignored }
                    complete(folder)
                    return .handled
                }
            Divider()
            list(folders, highlighted: current)
            if isRunning, showsMacs, let selectedHost {
                Divider()
                Text("This chat stays on \(selectedHost.name) until its reply is done.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
            }
            if let onChooseOther {
                Divider()
                Button {
                    dismiss()
                    onChooseOther()
                } label: {
                    HStack {
                        Text("Choose Other…")
                        Spacer()
                        Text(verbatim: "⌘O").font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 13)
                    .frame(height: Self.rowHeight + 4)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("o")
            }
        }
        .frame(width: showsMacs ? 380 : 340, height: 330)
        .onChange(of: query) { highlighted = nil }
        .task {
            recents = ask.recentFolders(on: Set(ask.hosts.map(\.id)))
            #if os(macOS)
                isSearching = true
            #endif
            await ask.hearFolders()
            recents = ask.recentFolders(on: Set(ask.hosts.map(\.id)))
        }
        .task(id: trimmedQuery) {
            guard let find, !trimmedQuery.isEmpty else {
                found = []
                return
            }
            let folders = await find(trimmedQuery)
            if !Task.isCancelled { found = folders }
        }
    }

    @ViewBuilder
    private func list(_ folders: [AskFolder], highlighted: AskFolder?) -> some View {
        if folders.isEmpty {
            Text("No folders found")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(folders.enumerated()), id: \.element.id) { index, folder in
                            row(folder, index: index, isHighlighted: folder == highlighted)
                        }
                    }
                    .padding(5)
                }
                .onChange(of: highlighted, initial: true) { _, folder in proxy.scrollTo(folder) }
            }
        }
    }

    private func row(_ folder: AskFolder, index: Int, isHighlighted: Bool) -> some View {
        let host = ask.hosts.first { $0.id == folder.hostID }
        let isOffline = host?.isReachable == false
        return Button {
            choose(folder)
        } label: {
            HStack(spacing: 7) {
                Group {
                    if folder.path == nil {
                        Image(systemName: "circle.slash").accessibilityHidden(true)
                    } else {
                        OrbitAskFolderIcon(entry: ask.entry(of: folder))
                    }
                }
                .foregroundStyle(.secondary)
                .frame(width: 18)
                Text(verbatim: ask.name(of: folder)).lineLimit(1).layoutPriority(1)
                Text(verbatim: folder.place).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if showsMacs, let host {
                    Label(
                        isOffline ? String(localized: "\(host.name), offline") : host.name,
                        systemImage: isOffline ? "wifi.slash" : host.symbol
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                if folder == ask.resolved(selected) {
                    Image(systemName: "checkmark").fontWeight(.semibold).accessibilityHidden(true)
                }
                #if os(macOS)
                    if index < 9 { Text(verbatim: "⌘\(index + 1)").font(.caption).foregroundStyle(.tertiary) }
                #endif
            }
            .padding(.horizontal, 8)
            .frame(height: Self.rowHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(index < 9 ? KeyboardShortcut(KeyEquivalent(Character("\(index + 1)"))) : nil)
        .disabled(!canChoose(folder))
        .opacity(canChoose(folder) ? 1 : 0.5)
        .background(isHighlighted ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
        .onHover { if $0, canChoose(folder) { highlighted = folder } }
        .help(folder.path.map(AskFolder.short) ?? "")
        .accessibilityAddTraits(folder == ask.resolved(selected) ? .isSelected : [])
        .id(folder)
    }

    // MARK: - Actions

    private func canChoose(_ folder: AskFolder) -> Bool {
        guard folder.hostID != selected.hostID else { return true }
        return !isRunning && ask.hosts.first { $0.id == folder.hostID }?.isReachable == true
    }

    /// The row Return chooses: the one the arrows or pointer reached, else the first that can be, or the chosen one
    /// before anything is typed.
    private func highlighted(in folders: [AskFolder]) -> AskFolder? {
        let folders = folders.filter(canChoose)
        return folders.first { $0 == highlighted }
            ?? (trimmedQuery.isEmpty ? folders.first { $0 == ask.resolved(selected) } : nil) ?? folders.first
    }

    private func highlight(_ step: Int, in folders: [AskFolder]) -> KeyPress.Result {
        let current = highlighted(in: folders)
        let folders = folders.filter(canChoose)
        guard let index = folders.firstIndex(where: { $0 == current }) else { return .ignored }
        highlighted = folders[(index + step + folders.count) % folders.count]
        return .handled
    }

    private func complete(_ folder: AskFolder) {
        if let path = folder.path { query = AskFolder.short(path) + "/" }
    }

    private func choose(_ folder: AskFolder) {
        guard canChoose(folder) else { return }
        if folder.hostID == nil,
            found.contains(where: {
                ask.resolved(AskFolder(path: $0.path)) == folder && !$0.isUsable
            })
        {
            return complete(folder)
        }
        onSelect(folder)
        dismiss()
    }
}
