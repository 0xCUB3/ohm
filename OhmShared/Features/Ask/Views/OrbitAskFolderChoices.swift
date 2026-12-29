import SwiftUI

/// A menu of where a chat may work: the folders chats used last, under each Mac that runs Ask, or none there.
struct OrbitAskFolderChoices: View {
    // MARK: - Static Variables

    private static let maximumRecents = 8

    // MARK: - Variables

    @AppStorage("ohm.ask.autoOffloadWhenBusy") private var autoOffloadWhenBusy = true
    let ask: AskSessionStore
    let selected: AskFolder
    /// A chat at work stays on its Mac.
    let isRunning: Bool
    let onSelect: (AskFolder) -> Void
    /// The chat, once it has something to move to another Mac.
    var chatID: UUID?
    /// Whether this chat already has turns or a remote session (locks switching on or off the local device on mobile).
    var locksLocalHostSwitch = false
    /// Whether to show a View Screen action inside each reachable remote Mac section.
    var showsViewScreen = false
    /// Whether to include the Offload When Busy toggle when multiple hosts exist.
    var showsAutoOffloadToggle = true
    /// Looks for a folder on that Mac no chat has used yet.
    let onChooseOther: (BrowserAskHost) -> Void

    // MARK: - Body

    var body: some View {
        let hosts = ask.hosts
        let recents = ask.recentFolders(on: Set(hosts.map(\.id)))
        let current = ask.resolved(selected)
        let movable = chatID.map { ask.macs(toMove: $0) } ?? []
        ForEach(hosts) { host in
            if showsViewScreen, host.id == nil {
                Section {
                    Toggle(
                        isOn: Binding(
                            get: { current.hostID == nil },
                            set: { _ in onSelect(AskFolder(hostID: nil)) })
                    ) {
                        Label(host.name, systemImage: host.symbol)
                    }
                }
                .labelStyle(.titleAndIcon)
                .disabled((isRunning || locksLocalHostSwitch) && selected.hostID != nil)
            } else {
                let isUnavailable =
                    host.id != selected.hostID
                    && (isRunning || !host.isReachable || (locksLocalHostSwitch && selected.hostID == nil))
                let used = recents.filter { $0.hostID == host.id }.prefix(Self.maximumRecents)
                let isElsewhere = current.path == nil || current.hostID != host.id || used.contains(current)
                let folders = isElsewhere ? Array(used) : [current] + used
                Section {
                    Group {
                        if host.id != current.hostID, current.path != nil, let chatID, movable.contains(host) {
                            Button("Move “\(ask.name(of: current))” Here", systemImage: "arrow.left.arrow.right") {
                                ask.move(chatID, to: host)
                            }
                        }
                        ForEach(folders) { folder in
                            choice(
                                folder, current,
                                isAmbiguous: folders.count { ask.name(of: $0) == ask.name(of: folder) } > 1)
                        }
                        choice(AskFolder(hostID: host.id), current)
                        #if os(macOS)
                            Button("Choose Other…", systemImage: "folder.badge.plus") { onChooseOther(host) }
                                .keyboardShortcut(host.id == hosts.first?.id ? KeyboardShortcut("o") : nil)
                        #else
                            Button("Choose Other…", systemImage: "folder.badge.plus") { onChooseOther(host) }
                        #endif
                    }
                    .disabled(isUnavailable)
                    if showsViewScreen, host.isReachable, let id = host.id {
                        OrbitViewScreenButton(macID: id, macName: host.name)
                    }
                } header: {
                    if !ask.runsLocally || hosts.count > 1 {
                        Text(verbatim: header(of: host))
                    }
                }
                .labelStyle(.titleAndIcon)
            }
        }
        if showsAutoOffloadToggle, hosts.count > 1 {
            Section {
                Toggle(isOn: $autoOffloadWhenBusy) {
                    Label("Offload When Busy", systemImage: "arrow.triangle.branch")
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    // MARK: - Actions - Subviews

    /// The Mac's name, with why it can't be chosen now.
    private func header(of host: BrowserAskHost) -> String {
        if !host.isReachable { return String(localized: "\(host.name) (Offline)") }
        if isRunning && host.id != selected.hostID {
            return String(localized: "\(host.name) (After This Answer)")
        }
        if (host.load ?? ask.hostLoad(for: host.id))?.isOverloaded == true {
            return String(localized: "\(host.name) (Busy)")
        }
        return host.name
    }

    private func choice(_ folder: AskFolder, _ current: AskFolder, isAmbiguous: Bool = false) -> some View {
        Toggle(isOn: Binding(get: { folder == current }, set: { _ in onSelect(folder) })) {
            Text(verbatim: ask.name(of: folder))
            if isAmbiguous { Text(verbatim: folder.place) }
            if folder.path == nil {
                Image(systemName: "circle.slash")
            } else {
                OrbitAskFolderIcon(entry: ask.entry(of: folder))
            }
        }
    }
}
