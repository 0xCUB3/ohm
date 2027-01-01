import OhmCore
import SwiftUI

/// Every folder Ask can work in, matching OrbitAskModelPicker's craft: favorites and hosts down the left rail when
/// multiple Macs exist, a cross-host search bar at the top, and a single footer bar for No Folder and Choose Other.
struct OrbitAskFolderPicker: View {
    // MARK: - Types

    private enum Shelf: Hashable {
        case favorites
        case host(UUID?)
    }

    private struct Choice: Identifiable {
        let folder: AskFolder
        let host: BrowserAskHost

        var id: String { Self.key(for: folder) }

        static func key(for folder: AskFolder) -> String {
            "\(folder.hostID?.uuidString ?? "")|\(folder.path ?? "")"
        }
    }

    // MARK: - Static Variables

    #if os(macOS)
        private static let widthWithRail: CGFloat = 380
        private static let widthWithoutRail: CGFloat = 320
    #else
        private static let widthWithRail: CGFloat = 360
        private static let widthWithoutRail: CGFloat = 320
    #endif

    // MARK: - Variables

    let ask: AskSessionStore
    let selected: AskFolder
    /// A chat at work stays on its Mac.
    let isRunning: Bool
    let onSelect: (AskFolder) -> Void
    /// The chat, once it has something to move to another Mac.
    var chatID: UUID? = nil
    /// Whether this chat already has turns or a remote session (locks switching on or off the local device on mobile).
    var locksLocalHostSwitch = false
    /// Whether to show a View Screen action inside each reachable remote Mac pane.
    var showsViewScreen = false
    /// Looks for a folder on that Mac no chat has used yet.
    let onChooseOther: (BrowserAskHost) -> Void
    var onEditFolder: ((AskFolder) -> Void)? = nil
    var onConnectMac: (() -> Void)? = nil
    var canMoveToWorktree = false
    var isMovingToWorktree = false
    var onMoveToWorktree: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.ohmAccent) private var ohmAccent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("ohm.ask.favoriteFolders") private var favoriteIDs = ""
    @State private var shelf: Shelf?
    @State private var query = ""
    @State private var highlightedID: String?
    @State private var hoveredID: String?
    /// Return was pressed in the search field, which keeps the action it had before the arrows moved.
    @State private var isSubmitting = false

    private var favorites: [String] { favoriteIDs.split(separator: "\n").map(String.init) }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }

    // MARK: - Body

    var body: some View {
        let hosts = ask.hosts
        let showsRail = hosts.count > 1
        let current = ask.resolved(selected)
        let activeShelf = resolvedShelf(in: hosts, current: current, showsRail: showsRail)
        let shownHost = activeHost(for: activeShelf, in: hosts)
        let footerHost = shownHost ?? hosts.first { $0.id == current.hostID } ?? hosts.first
        let choices = visibleChoices(in: hosts, current: current, activeShelf: activeShelf)
        let highlighted = highlighted(in: choices, current: current)
        // A chat nobody wrote in yet has nothing to bring, and only starts there.
        let movable = chatID.flatMap { ask.threadMetadata($0)?.hasTurns == true ? ask.macs(toMove: $0) : nil } ?? []
        let canMoveHere =
            trimmedQuery.isEmpty
            && shownHost.map {
                $0.id != current.hostID && current.path != nil && chatID != nil && movable.contains($0)
            } == true

        OrbitFlyoutRailPicker(
            showsRail: showsRail,
            width: showsRail ? Self.widthWithRail : Self.widthWithoutRail,
            height: OrbitFlyout.pickerHeight,
            searchPrompt: "Search folders",
            query: $query,
            isSubmitting: $isSubmitting,
            onClearHighlight: { highlightedID = nil },
            onStepChoice: { highlight($0, in: choices, current: current) },
            onStepShelf: { changeShelf(by: $0, in: hosts, activeShelf: activeShelf) },
            onDismiss: close
        ) {
            rail(hosts: hosts, activeShelf: activeShelf)
        } content: {
            list(
                choices, highlighted: highlighted?.id, current: current, shownHost: shownHost,
                showsHostNames: showsRail && (shownHost == nil || !trimmedQuery.isEmpty),
                canMoveHere: canMoveHere)
            Divider()
            footer(target: footerHost, current: current)
        }
        .onChange(of: isSubmitting) {
            guard isSubmitting else { return }
            isSubmitting = false
            if let highlighted, !isUnavailable(highlighted.host) { choose(highlighted) }
        }
        .task { await ask.hearFolders() }
    }

    // MARK: - Actions - Subviews

    private func rail(hosts: [BrowserAskHost], activeShelf: Shelf) -> some View {
        OrbitFlyoutRail(
            isFavoritesSelected: trimmedQuery.isEmpty && activeShelf == .favorites,
            onSelectFavorites: { show(.favorites) },
            items: {
                ForEach(hosts) { host in
                    let muted = !host.isReachable || isUnavailable(host)
                    let dotColor = statusDotColor(of: host)
                    OrbitFlyoutRailTile(
                        title: hostTooltip(of: host),
                        isSelected: trimmedQuery.isEmpty && activeShelf == .host(host.id),
                        action: { show(.host(host.id)) }
                    ) {
                        Image(systemName: host.symbol)
                            .font(.system(size: 16))
                            .foregroundStyle(muted ? .tertiary : .primary)
                            .overlay(alignment: .bottomTrailing) {
                                if let dotColor {
                                    let cutout: Color = {
                                        #if os(macOS)
                                            Color(nsColor: .windowBackgroundColor)
                                        #else
                                            OrbitGround.popover(for: colorScheme)
                                        #endif
                                    }()
                                    Circle()
                                        .fill(dotColor)
                                        .frame(width: 6, height: 6)
                                        .padding(1.5)
                                        .background(cutout, in: .circle)
                                        .offset(x: 4, y: 3)
                                }
                            }
                    }
                }
            })
    }

    @ViewBuilder
    private func list(
        _ choices: [Choice], highlighted: String?, current: AskFolder, shownHost: BrowserAskHost?,
        showsHostNames: Bool, canMoveHere: Bool
    ) -> some View {
        let isDeviceOnly = trimmedQuery.isEmpty && showsViewScreen && shownHost?.id == nil && shownHost != nil
        let showsViewScreenRow =
            trimmedQuery.isEmpty && showsViewScreen && shownHost?.isReachable == true && shownHost?.id != nil
        let showsConnectRow = trimmedQuery.isEmpty && onConnectMac != nil
        if choices.isEmpty && !canMoveHere && !isDeviceOnly && !showsViewScreenRow && !showsConnectRow {
            Text(emptyTitle(shownHost: shownHost))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if canMoveHere, let shownHost, let chatID {
                            moveRow(current: current, to: shownHost, chatID: chatID)
                            if !choices.isEmpty {
                                Divider().padding(.horizontal, 10).padding(.vertical, 4)
                            }
                        }
                        if isDeviceOnly, let shownHost {
                            deviceOnlyRow(shownHost, current: current)
                        }
                        ForEach(Array(choices.enumerated()), id: \.element.id) { index, choice in
                            row(
                                choice, index: index, isHighlighted: choice.id == highlighted,
                                current: current, showsHost: showsHostNames)
                        }
                        if choices.isEmpty, !isDeviceOnly, !canMoveHere {
                            Text(emptyTitle(shownHost: shownHost))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding()
                                .frame(maxWidth: .infinity)
                        }
                        if showsViewScreenRow || showsConnectRow {
                            if !choices.isEmpty || isDeviceOnly || canMoveHere {
                                Divider().padding(.horizontal, 10).padding(.vertical, 4)
                            }
                            if showsViewScreenRow, let shownHost, let id = shownHost.id {
                                let viewScreenHovered = hoveredID == "__view_screen__"
                                OrbitViewScreenButton(macID: id, macName: shownHost.name)
                                    .buttonStyle(OrbitFlyoutPressStyle())
                                    .padding(.horizontal, 10)
                                    .frame(maxWidth: .infinity, minHeight: OrbitFlyout.rowHeight, alignment: .leading)
                                    .background(
                                        viewScreenHovered ? OrbitFlyout.hoverFill : .clear,
                                        in: RoundedRectangle(cornerRadius: OrbitFlyout.rowRadius, style: .continuous)
                                    )
                                    .animation(
                                        OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion),
                                        value: viewScreenHovered
                                    )
                                    .contentShape(.rect)
                                    .onHover { isInside in
                                        hoveredID =
                                            isInside
                                            ? "__view_screen__"
                                            : hoveredID == "__view_screen__" ? nil : hoveredID
                                    }
                            }
                            if showsConnectRow, let onConnectMac {
                                OrbitFlyoutRow(
                                    isSelected: false, isHighlighted: hoveredID == "__connect__", isAction: true
                                ) {
                                    close()
                                    onConnectMac()
                                } leading: {
                                    Image(systemName: "desktopcomputer").frame(width: OrbitFlyout.leadingIconWidth)
                                    Text("Connect to a Mac").lineLimit(1)
                                } trailing: {
                                    EmptyView()
                                }
                                .onHover { isInside in
                                    hoveredID = isInside ? "__connect__" : hoveredID == "__connect__" ? nil : hoveredID
                                }
                            }
                        }
                    }
                    .padding(OrbitFlyout.inset)
                }
                .onChange(of: highlighted, initial: true) { _, id in proxy.scrollTo(id) }
            }
        }
    }

    private func moveRow(current: AskFolder, to host: BrowserAskHost, chatID: UUID) -> some View {
        OrbitFlyoutRow(isSelected: false, isHighlighted: hoveredID == "__move__", isAction: true) {
            ask.move(chatID, to: host)
            close()
        } leading: {
            Image(systemName: "arrow.left.arrow.right").frame(width: OrbitFlyout.leadingIconWidth)
            Text("Move “\(ask.name(of: current))” Here").lineLimit(1)
        } trailing: {
            EmptyView()
        }
        .onHover { isInside in
            hoveredID = isInside ? "__move__" : hoveredID == "__move__" ? nil : hoveredID
        }
    }

    private func deviceOnlyRow(_ host: BrowserAskHost, current: AskFolder) -> some View {
        let isSelected = current.hostID == nil
        let isDisabled = isUnavailable(host)
        return OrbitFlyoutRow(isSelected: isSelected, isHighlighted: hoveredID == "__local__" && !isDisabled) {
            guard !isDisabled else { return }
            onSelect(AskFolder(hostID: nil))
            close()
        } leading: {
            Image(systemName: host.symbol).frame(width: OrbitFlyout.leadingIconWidth)
            Text(verbatim: host.name).lineLimit(1)
        } trailing: {
            if !isSelected { OrbitFlyoutCheckmarkSpace() }
        }
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.5 : 1)
        .onHover { isInside in
            hoveredID = isInside ? "__local__" : hoveredID == "__local__" ? nil : hoveredID
        }
    }

    private func row(
        _ choice: Choice, index: Int, isHighlighted: Bool, current: AskFolder, showsHost: Bool
    ) -> some View {
        let folder = choice.folder
        let isSelected = folder == current
        let isDisabled = isUnavailable(choice.host)
        let name = ask.name(of: folder)
        let place = folder.place
        let hostNote = showsHost ? choice.host.name : nil
        let subtitle = [hostNote, place.isEmpty ? nil : place].compactMap(\.self).joined(separator: " · ")
        let helpText = [name, folder.path.map(AskFolder.short), hostNote]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        return OrbitFlyoutRow(isSelected: isSelected, isHighlighted: isHighlighted && !isDisabled) {
            guard !isDisabled else { return }
            choose(choice)
        } leading: {
            OrbitAskFolderIcon(entry: ask.entry(of: folder))
                .frame(width: OrbitFlyout.leadingIconWidth)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name).lineLimit(1).truncationMode(.tail)
                if !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.vertical, subtitle.isEmpty ? 0 : 2)
        } trailing: {
            if !isDisabled { OrbitFlyoutShortcutLabel(index: index) }
            Color.clear.frame(width: OrbitFlyout.starWidth, height: 1)
            if !isSelected { OrbitFlyoutCheckmarkSpace() }
        }
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.5 : 1)
        .keyboardShortcut(OrbitFlyoutShortcutLabel.shortcut(at: index))
        .help(Text(verbatim: helpText))
        // Over the row rather than in it, since a button in a button's label can't be told apart by VoiceOver.
        .overlay(alignment: .trailing) {
            OrbitFlyoutFavoriteOverlay(id: choice.id, isHovered: hoveredID == choice.id, favoriteIDs: $favoriteIDs)
        }
        .contextMenu { rowContextMenu(choice, isCurrent: isSelected) }
        .onHover { isInside in
            hoveredID = isInside ? choice.id : hoveredID == choice.id ? nil : hoveredID
            if isInside, !isDisabled { highlightedID = choice.id }
        }
    }

    @ViewBuilder
    private func rowContextMenu(_ choice: Choice, isCurrent: Bool) -> some View {
        let folder = choice.folder
        Group {
            #if os(macOS)
                if folder.hostID == nil, let path = folder.path {
                    OrbitAskOpenFolderMenu(path: path)
                }
                if isCurrent, canMoveToWorktree, let onMoveToWorktree {
                    Button("Move to Worktree", systemImage: "arrow.triangle.branch") {
                        close()
                        onMoveToWorktree()
                    }
                    .disabled(isMovingToWorktree)
                }
            #endif
            if let onEditFolder {
                Button("Folder Settings…", systemImage: "gearshape") {
                    close()
                    onEditFolder(folder)
                }
            }
        }
        .labelStyle(.titleAndIcon)
    }

    private func footer(target: BrowserAskHost?, current: AskFolder) -> some View {
        let isDeviceOnly = showsViewScreen && target?.id == nil && target != nil
        let isNoFolderSelected = target.map { current.hostID == $0.id && current.path == nil } ?? false
        let isTargetUnavailable = target.map(isUnavailable) ?? true
        return HStack(spacing: 4) {
            footerButton(
                id: "__no_folder__",
                title: isDeviceOnly
                    ? (target?.name ?? String(localized: "This Device")) : String(localized: "No Folder"),
                symbol: isDeviceOnly ? (target?.symbol ?? "iphone") : "circle.slash",
                isSelected: isNoFolderSelected,
                isDisabled: target == nil || isTargetUnavailable
            ) {
                guard let target, !isTargetUnavailable else { return }
                onSelect(AskFolder(hostID: target.id))
                close()
            }

            Spacer(minLength: 4)

            if let target, !isDeviceOnly {
                let chooseButton = footerButton(
                    id: "__choose_other__",
                    title: String(localized: "Choose Other…"),
                    symbol: "folder.badge.plus",
                    isSelected: false,
                    isDisabled: isTargetUnavailable
                ) {
                    guard !isTargetUnavailable else { return }
                    close()
                    onChooseOther(target)
                }
                #if os(macOS)
                    chooseButton.keyboardShortcut("o")
                #else
                    chooseButton
                #endif
            }
        }
        .padding(OrbitFlyout.inset)
    }

    private func footerButton(
        id: String, title: String, symbol: String, isSelected: Bool, isDisabled: Bool, action: @escaping () -> Void
    ) -> some View {
        let rowShape = RoundedRectangle(cornerRadius: OrbitFlyout.rowRadius, style: .continuous)
        let isHovered = hoveredID == id && !isDisabled
        return Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).imageScale(.small)
                Text(verbatim: title).lineLimit(1)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(ohmAccent)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: OrbitFlyout.rowHeight)
            .background(
                isSelected
                    ? OrbitFlyout.selectionFill(accent: ohmAccent)
                    : isHovered ? OrbitFlyout.hoverFill : .clear,
                in: rowShape
            )
            .animation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion), value: isHovered)
            .contentShape(rowShape)
        }
        .buttonStyle(OrbitFlyoutPressStyle())
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.5 : 1)
        .onHover { isInside in
            hoveredID = isInside ? id : hoveredID == id ? nil : hoveredID
        }
    }

    // MARK: - Actions

    private func resolvedShelf(in hosts: [BrowserAskHost], current: AskFolder, showsRail: Bool) -> Shelf {
        guard showsRail else { return .host(hosts.first?.id) }
        if let shelf {
            if case .host(let id) = shelf, !hosts.contains(where: { $0.id == id }) {
                return .host(hosts.first?.id)
            }
            return shelf
        }
        if hosts.contains(where: { $0.id == current.hostID }) { return .host(current.hostID) }
        return .host(hosts.first?.id)
    }

    private func activeHost(for activeShelf: Shelf, in hosts: [BrowserAskHost]) -> BrowserAskHost? {
        guard trimmedQuery.isEmpty, case .host(let id) = activeShelf else { return nil }
        return hosts.first { $0.id == id }
    }

    private func visibleChoices(in hosts: [BrowserAskHost], current: AskFolder, activeShelf: Shelf) -> [Choice] {
        let recents = ask.recentFolders(on: Set(hosts.map(\.id)))
        let all = hosts.flatMap { host -> [Choice] in
            if showsViewScreen, host.id == nil { return [] }
            let used = recents.filter { $0.hostID == host.id }
            let needsCurrent = current.path != nil && current.hostID == host.id && !used.contains(current)
            let folders = needsCurrent ? [current] + used : used
            return folders.map { Choice(folder: $0, host: host) }
        }
        let favoriteSet = Set(favorites)
        if !trimmedQuery.isEmpty {
            let words = trimmedQuery.split(separator: " ")
            let matches = all.filter { choice in
                let haystack = "\(ask.name(of: choice.folder)) \(choice.folder.place) \(choice.host.name)"
                return words.allSatisfy { haystack.localizedCaseInsensitiveContains($0) }
            }
            return matches.filter { favoriteSet.contains($0.id) } + matches.filter { !favoriteSet.contains($0.id) }
        }
        guard case .host(let id) = activeShelf else {
            return favorites.compactMap { fav in all.first { $0.id == fav } }
        }
        let hostChoices = all.filter { $0.host.id == id }
        return hostChoices.filter { favoriteSet.contains($0.id) }
            + hostChoices.filter { !favoriteSet.contains($0.id) }
    }

    private func isUnavailable(_ host: BrowserAskHost) -> Bool {
        if showsViewScreen, host.id == nil {
            return (isRunning || locksLocalHostSwitch) && selected.hostID != nil
        }
        return host.id != selected.hostID
            && (isRunning || !host.isReachable || (locksLocalHostSwitch && selected.hostID == nil))
    }

    private func hostTooltip(of host: BrowserAskHost) -> String {
        if !host.isReachable { return String(localized: "\(host.name) (Offline)") }
        if isRunning && host.id != selected.hostID { return String(localized: "\(host.name) (After This Answer)") }
        if (host.load ?? ask.hostLoad(for: host.id))?.isOverloaded == true {
            return String(localized: "\(host.name) (Busy)")
        }
        return host.name
    }

    private func statusDotColor(of host: BrowserAskHost) -> Color? {
        if !host.isReachable { return .secondary }
        if (host.load ?? ask.hostLoad(for: host.id))?.isOverloaded == true { return OhmStatusTone.warning.color }
        return nil
    }

    private func emptyTitle(shownHost: BrowserAskHost?) -> String {
        if !trimmedQuery.isEmpty { return String(localized: "No folders found") }
        guard let shownHost else { return String(localized: "Star a folder to keep it here.") }
        if !shownHost.isReachable { return String(localized: "\(shownHost.name) is offline.") }
        return String(localized: "No recent folders")
    }

    /// The row Return chooses: the one the arrows or pointer reached, else the folder in use, else the first.
    private func highlighted(in choices: [Choice], current: AskFolder) -> Choice? {
        let selectable = choices.filter { !isUnavailable($0.host) }
        return selectable.first { $0.id == highlightedID }
            ?? selectable.first { $0.folder == current }
            ?? selectable.first
    }

    private func highlight(_ step: Int, in choices: [Choice], current: AskFolder) -> KeyPress.Result {
        let ids = choices.filter { !isUnavailable($0.host) }.map(\.id)
        guard let next = OrbitFlyout.steppedID(by: step, from: highlighted(in: choices, current: current)?.id, in: ids)
        else { return .ignored }
        highlightedID = next
        return .handled
    }

    /// Goes to the shelf above or below while nothing is typed, when the arrows have no text to move in.
    private func changeShelf(by step: Int, in hosts: [BrowserAskHost], activeShelf: Shelf) -> KeyPress.Result {
        guard query.isEmpty,
            let next = OrbitFlyout.steppedID(
                by: step, from: activeShelf, in: [.favorites] + hosts.map { Shelf.host($0.id) })
        else { return .ignored }
        show(next)
        return .handled
    }

    private func show(_ target: Shelf) {
        shelf = target
        query = ""
        highlightedID = nil
    }

    private func choose(_ choice: Choice) {
        onSelect(choice.folder)
        close()
    }

    private func close() {
        if let onDismiss { onDismiss() } else { dismiss() }
    }
}
