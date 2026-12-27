import SwiftUI

/// Native SwiftUI `Picker` of Spaces with symbol (or lock icon when locked).
struct OrbitSpacePicker: View {
    let model: MobileBrowserRootModel
    private var selection: Binding<UUID> {
        Binding(
            get: { model.browser.shownSpace?.id ?? model.browser.selectedSpaceID },
            set: { if $0 != (model.browser.shownSpace?.id ?? model.browser.selectedSpaceID) { model.selectSpace($0) } })
    }

    static func symbolName(for space: SpaceModel, isLocked: Bool) -> String {
        isLocked ? "lock.fill" : (space.settings.symbol.isEmpty ? "circle.fill" : space.settings.symbol)
    }

    var body: some View {
        Picker("Spaces", selection: selection) {
            ForEach(model.browser.availableSpaces) { space in
                Label(
                    space.settings.name,
                    systemImage: Self.symbolName(for: space, isLocked: model.spaceAccess.isLocked(space))
                ).tag(space.id)
            }
        }
        .labelStyle(.titleAndIcon)
    }
}

/// Space Picker pill menu for switching isolated Spaces and profiles.
struct OrbitSpacePickerButton: View {
    let model: MobileBrowserRootModel
    let privateBrowsing: MobilePrivateBrowsingSwitch
    var isInToolbar = false
    var isInMenu = false
    private var currentSpace: SpaceModel? { model.browser.shownSpace }

    var body: some View {
        Menu {
            OrbitSpacePicker(model: model)
            if let currentSpace, model.spaceAccess.canLock(currentSpace) {
                Section { OrbitLockSpaceButton(space: currentSpace, access: model.spaceAccess) }
                    .labelStyle(.titleAndIcon)
            }
            Section {
                Button("History", systemImage: "clock") { model.send(.present(.history)) }
                Button("Archive", systemImage: "archivebox") { model.send(.present(.archive)) }
                Button("Downloads", systemImage: "arrow.down.circle", action: model.presentDownloads)
                Button("Passwords", systemImage: "key") { model.openSettings(section: .passwords) }
            }.labelStyle(.titleAndIcon).disabled(model.selectedSpaceIsLocked)
            Section {
                OrbitMobilePrivateBrowsingButton(
                    isPrivate: model.browser.isPrivateBrowsing, toggle: privateBrowsing.toggle)
                Button("Settings", systemImage: "gearshape") { model.openSettings() }
                    .disabled(model.selectedSpaceIsLocked)
                if isInToolbar { OrbitIPadCustomizeToolbarButton(model: model) }
            }.labelStyle(.titleAndIcon)
        } label: {
            Label(
                isInMenu ? String(localized: "Spaces") : currentSpace?.settings.name ?? String(localized: "Space"),
                systemImage: model.browser.isPrivateBrowsing ? "hand.raised" : "square.grid.2x2"
            ).lineLimit(1)
        }.accessibilityLabel(Text("Switch Space"))
            .accessibilityValue(
                model.browser.isPrivateBrowsing
                    ? Text("Private Browsing") : Text(currentSpace?.settings.name ?? String(localized: "Space")))
    }
}

/// Locks an open Space again before the person leaves it.
struct OrbitLockSpaceButton: View {
    let space: SpaceModel
    let access: BrowserSpaceAccessController

    var body: some View {
        Button("Lock Space", systemImage: "lock.fill") { access.lock(space.id) }
    }
}

/// The pages behind the shown one, or those after it, as a menu's items.
struct OrbitMobileHistoryItems: View {
    let model: MobileBrowserRootModel
    let page: MobileBrowserPage
    let isForward: Bool
    private var items: [BrowserNavigationHistoryItem] { isForward ? page.forwardHistory : page.backHistory }

    var body: some View {
        ForEach(items) { item in
            Button(action: {
                guard model.selectedPage === page, items.contains(item) else { return }
                page.goToHistory(item)
            }) { Label(item.title, systemImage: "globe") }
        }
        .labelStyle(.titleAndIcon)
    }
}

/// Goes into Private Browsing, or out of it.
struct OrbitMobilePrivateBrowsingButton: View {
    let isPrivate: Bool
    let toggle: () -> Void
    var body: some View {
        Button(
            isPrivate ? "Exit Private Browsing" : "Private Browsing",
            systemImage: isPrivate ? "xmark.circle" : "hand.raised", action: toggle)
    }
}

/// Reopen and up to five recently closed tabs from the active Space's archive.
struct OrbitMobileRecentlyClosedMenu: View {
    // MARK: - Static Variables

    private static let recentLimit = 5

    // MARK: - Variables

    let model: MobileBrowserRootModel

    private var entries: [ArchivedTabState] {
        guard let space = model.browser.shownSpace, !model.selectedSpaceIsLocked else { return [] }
        return Array(
            space.archive.entries
                .filter { !$0.reason.isExplicitDeletion && $0.tab.surface.showsPage }
                .sorted { $0.archivedAt > $1.archivedAt }
                .prefix(Self.recentLimit))
    }

    // MARK: - Body

    var body: some View {
        let entries = entries
        if !entries.isEmpty {
            Group {
                Button("Reopen Closed Tab", systemImage: "arrow.uturn.backward") {
                    guard model.browser.reopenClosedTab() else { return }
                    model.pages.select()
                    if model.overview.phase.isOpenOrOpening { model.overview.close() }
                }
                Menu("Recently Closed Tabs", systemImage: "clock.arrow.circlepath") {
                    Group {
                        ForEach(entries, id: \.tab.id) { entry in
                            Button(entry.tab.displayTitle, systemImage: "globe") { restore(entry) }
                        }
                    }
                    .labelStyle(.titleAndIcon)
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    // MARK: - Actions

    private func restore(_ entry: ArchivedTabState) {
        guard let space = model.browser.shownSpace else { return }
        guard model.browser.restoreArchivedTab(entry.tab.id, matching: BrowserSpaceRuntimeAssignment(space: space))
        else { return }
        model.pages.select()
        if model.overview.phase.isOpenOrOpening { model.overview.close() }
    }
}

/// Shared context menu for tabs across iPhone, iPad, and Tab Overview.
/// All copied and shared URLs pass through Super Copy (`browser.core.linkToCopy(_:title:)`).
struct OrbitMobileTabMenu: View {
    let tab: TabStateModel
    let model: MobileBrowserRootModel
    var isInList = false
    var offersSplit = false
    var onAskAboutPage: (() -> Void)? = nil
    private var browser: BrowserStore { model.browser }
    private var page: MobileBrowserPage? { tab.id == browser.shownTab?.id ? model.pages.activePage : nil }
    private var savedURL: URL? { tab.url.flatMap(URL.init(string:)) }

    private func documentURL(in space: SpaceModel) -> URL? {
        if let page { return page.live.documentURL }
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        return model.pages.residentPage(matching: assignment)?.live.documentURL ?? savedURL
    }

    // MARK: - Body

    var body: some View {
        if let space = browser.shownSpace {
            // Safari's order: reading, sharing, the page, then the tab.
            if let page, page.readerModeState.canToggle {
                Section {
                    Button(action: page.toggleReaderMode) {
                        Label(page.readerModeState.actionTitle, systemImage: "text.page")
                    }
                    if page.readerModeState.isActive { BrowserReaderAppearanceMenu() }
                }
                .labelStyle(.titleAndIcon)
            }
            Section {
                if tab.surface == .webPage, let url = page?.live.displayURL ?? savedURL {
                    let copied = browser.core.linkToCopy(url, title: page?.live.title ?? tab.displayTitle)
                    if let cleanURL = copied.url {
                        ShareLink(item: cleanURL) { Label("Share", systemImage: "square.and.arrow.up") }
                        Button("Copy Link", systemImage: "doc.on.doc") { BrowserPageLinkClipboard.copy(copied) }
                    }
                }
                Button(
                    tab.placement == .pinned ? "Unpin" : "Pin",
                    systemImage: tab.placement == .pinned ? "pin.slash" : "pin"
                ) { _ = try? browser.togglePin(tab.id) }
            }
            .labelStyle(.titleAndIcon)
            if tab.surface == .webPage { Section { pageItems(in: space) }.labelStyle(.titleAndIcon) }
            Section { tabItems(in: space) }.labelStyle(.titleAndIcon)
        }
    }

    // MARK: - Actions - Items

    @ViewBuilder private func pageItems(in space: SpaceModel) -> some View {
        if let page {
            if !page.readerModeState.isActive { BrowserTranslationMenuItem(translation: page.translation) }
            Button("Find on Page", systemImage: "text.page.badge.magnifyingglass") { model.findOnPage() }
            Menu("Page Zoom", systemImage: "plus.magnifyingglass") {
                Group {
                    Button("Zoom In", systemImage: "plus.magnifyingglass") { page.zoomIn() }
                    Button("Actual Size", systemImage: "1.magnifyingglass") { page.resetZoom() }
                    Button("Zoom Out", systemImage: "minus.magnifyingglass") { page.zoomOut() }
                }
                .labelStyle(.titleAndIcon)
            }
        }
        if let url = documentURL(in: space),
            let blocking = SiteContentBlockingSwitch(core: browser.core, spaceID: space.id, url: url)
        {
            if page != nil, !isInList {
                if model.canHideElements {
                    Button("Hide Elements", systemImage: "eye.slash", action: model.hideElements)
                }
                Button("Ad Blocker", systemImage: "shield.lefthalf.filled") { model.send(.present(.adBlocker)) }
            } else {
                Button(blocking.menuTitle, systemImage: blocking.menuSystemImage) {
                    Task { await model.toggleAdBlocker(blocking, for: tab.id) }
                }
            }
        }
        if !browser.isPrivateBrowsing, OhmAIFeatures.shared.isEnabled, page?.live.displayURL ?? savedURL != nil {
            Button("Ask about Page", systemImage: "sparkles") {
                if let onAskAboutPage { return onAskAboutPage() }
                model.selectTab(tab.id)
                model.startAsking(attachingPage: true)
            }
        }
        if page != nil, !isInList {
            Button("Report a Problem", systemImage: "exclamationmark.bubble") { model.reportProblem() }
        }
    }

    @ViewBuilder private func tabItems(in space: SpaceModel) -> some View {
        let isShown = tab.id == browser.shownTab?.id
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        if let audio = model.pages.mediaSession(matching: assignment), audio.isAudible || audio.isMuted {
            Button(
                audio.isMuted ? "Unmute Tab" : "Mute Tab",
                systemImage: audio.isMuted ? "speaker.wave.2" : "speaker.slash"
            ) { model.pages.setMuted(!audio.isMuted, matching: assignment) }
            .labelStyle(.titleAndIcon)
        }
        if tab.surface == .webPage {
            Button("Duplicate Tab", systemImage: "plus.square.on.square") {
                _ = browser.duplicateTab(tab.id, in: space.id)
                model.pages.select()
            }
            if !isShown { Button("Reload", systemImage: "arrow.clockwise") { model.reloadTab(tab.id) } }
        }
        if offersSplit,
            browser.canSplitTabWithSelectedTab(tab.id, matching: BrowserSpaceRuntimeAssignment(space: space))
        {
            Button("Split with Current Tab", systemImage: "rectangle.split.2x1") { model.splitWithShownTab(tab.id) }
        }
        if tab.splitGroupID != nil, !model.selectedSpaceIsLocked, !isShown || browser.allows(.separateSplitTabs) {
            Button("Separate Tabs", systemImage: "rectangle.split.2x1.slash") {
                model.separateSplit(containing: tab.id)
            }
        }
        let destinations = model.moveDestinations(for: tab)
        if !destinations.isEmpty {
            Menu("Move to Space", systemImage: "arrow.right.square") {
                ForEach(destinations) { destination in
                    Button(
                        destination.settings.name,
                        systemImage: OrbitSpacePicker.symbolName(for: destination, isLocked: false)
                    ) { model.moveTab(tab.id, to: destination) }
                }
                .labelStyle(.titleAndIcon)
            }
        }
        if !tab.placement.isDurable {
            Button("Close Tab", systemImage: "xmark", role: .destructive) { model.closeTab(tab.id) }
        }
    }
}

/// A row of another device's tabs in the tab overview, as tall as a saved tab's.
struct OrbitMobileDeviceTabCard: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline).padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(.primary.opacity(configuration.isPressed ? 0.08 : 0), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
    }
}

/// Rounded Favorites tile grid shown only when pinned favorites exist.
struct OrbitFavoritesGridView: View {
    let model: MobileBrowserRootModel
    let onSelect: (UUID) -> Void
    private var favorites: [TabStateModel] {
        model.browser.shownSpace?.shownPins.filter(OrbitMobileTokens.isVisibleMobileTab) ?? []
    }

    var body: some View {
        if !favorites.isEmpty {
            let columnCount = min(4, max(1, favorites.count))
            let columns = Array(
                repeating: GridItem(.flexible(minimum: 44, maximum: 88), spacing: 8), count: columnCount)
            let maxGridWidth = CGFloat(columnCount) * 88 + CGFloat(max(0, columnCount - 1)) * 8
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(favorites) { tab in
                    let isSelected = tab.id == model.browser.shownTab?.id
                    Button(action: { onSelect(tab.id) }) {
                        OrbitMobileFavoriteTile(
                            tab: tab, favicons: model.browser.core.state.favicons, isSelected: isSelected)
                    }.buttonStyle(OrbitFavoriteTileButtonStyle(pressedScale: 0.97))
                        .contextMenu {
                            Button("Unpin", systemImage: "pin.slash") {
                                _ = try? model.browser.togglePin(tab.id)
                            }.labelStyle(.titleAndIcon)
                        }.accessibilityLabel(Text(tab.displayTitle))
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .frame(maxWidth: maxGridWidth)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}

/// One favorite, on the ground a selected row has, and a quieter fill of its own otherwise.
private struct OrbitMobileFavoriteTile: View {
    // MARK: - Variables

    let tab: TabStateModel
    let favicons: FaviconAssets
    let isSelected: Bool
    @State private var isHovered = false

    // MARK: - Body

    var body: some View {
        OrbitMobileTabFavicon(tab: tab, favicons: favicons, size: 20, cornerRadius: 4)
            .orbitSidebarFavoriteTileChrome(
                cornerRadius: OrbitMobileTokens.ipadFavoriteTileRadius,
                height: max(44, OrbitMobileTokens.ipadFavoriteTileHeight),
                fill: isSelected ? .clear : .primary.opacity(isHovered ? 0.10 : 0.06)
            )
            .background {
                OrbitRowGround(
                    state: isSelected ? .selected : .idle, radius: OrbitMobileTokens.ipadFavoriteTileRadius)
            }
            .onHover { isHovered = $0 }
    }
}

/// A folder's own symbol in its own color, or the Space's where it has none, as the Mac's sidebar shows it.
private struct OrbitMobileFolderIcon: View {
    // MARK: - Variables

    let folder: FolderStateModel
    let space: SpaceModel
    @Environment(\.self) private var environment

    private var symbol: String {
        folder.symbol.flatMap { $0.isEmpty ? nil : $0 } ?? (folder.isCollapsed ? "folder" : "folder.fill")
    }

    private var tint: Color {
        guard let color = folder.color, !color.matches(.folderDefault) else {
            return space.settings.accent.color(with: environment.ohmAccent)
        }
        return Color(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: color.alpha)
    }

    // MARK: - Body

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(
                environment.colorScheme == .dark ? Self.lifted(tint.resolve(in: environment)) : tint)
    }

    // MARK: - Actions

    /// `color` as it reads on a dark sidebar: brighter in its own hue, and lighter once that is at its brightest.
    private static func lifted(_ color: Color.Resolved) -> Color {
        let least: Float = 0.24
        let luminance = 0.2126 * color.linearRed + 0.7152 * color.linearGreen + 0.0722 * color.linearBlue
        guard luminance < least else { return Color(color) }
        let brightest = max(color.linearRed, color.linearGreen, color.linearBlue)
        let gain = brightest > 0 ? min(least / luminance, 1 / brightest) : 1
        let white = max(0, (least - luminance * gain) / (1 - luminance * gain))
        func channel(_ value: Float) -> Double { Double(value * gain * (1 - white) + white) }
        return Color(
            .sRGBLinear, red: channel(color.linearRed), green: channel(color.linearGreen),
            blue: channel(color.linearBlue), opacity: Double(color.opacity))
    }
}

/// A Space's tabs or its agents' chats in the iPad sidebar. The tab it shows decides which, so any way to a tab or a chat
/// moves the switch along.
struct OrbitIPadSpaceList: View {
    // MARK: - Types

    private enum Side { case tabs, agents }

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let space: SpaceModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var side: Binding<Side> {
        Binding(
            get: { model.showsAgentsAlone ? .agents : .tabs },
            set: { if $0 == .agents { model.showAgents() } else { model.showLastPage() } })
    }

    // MARK: - Body

    var body: some View {
        let showsAgents = model.showsAgentsAlone
        VStack(spacing: 0) {
            if model.switchesToAgents { sideSwitch }
            ZStack {
                if showsAgents {
                    OrbitMobileAskChatList(model: model).transition(.opacity)
                } else {
                    OrbitUnboxedTabListView(model: model, space: space).transition(.opacity)
                }
            }
            .animation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion), value: showsAgents)
        }
    }

    // MARK: - Actions - Subviews

    private var sideSwitch: some View {
        Picker("Sidebar", selection: side) {
            Text("Tabs").tag(Side.tabs)
            Text("Agents").tag(Side.agents)
        }
        .pickerStyle(.segmented).labelsHidden()
        .overlay {
            // A segment holds only words, so the dot lies beside a copy of them.
            HStack(spacing: 0) {
                Color.clear
                Text("Agents").font(.footnote.weight(.semibold)).hidden()
                    .overlay(alignment: .trailing) { OrbitMobileAgentsDot(model: model).offset(x: 11) }
                    .frame(maxWidth: .infinity)
            }
            .allowsHitTesting(false)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }
}

/// A dot while chats of the shown Space work or need the person. It reads the chats' states rather than the chats, so
/// a streamed reply never draws it again.
struct OrbitMobileAgentsDot: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    /// Whether it leaves out the open chat and those only at work.
    var isForOtherChats = false
    @Environment(\.ohmAccent) private var ohmAccent

    /// The most pressing state there is to tell of. A failure the person saw is no news.
    private var state: BrowserAskLifecycleState? {
        guard model.switchesToAgents, let space = model.browser.shownSpace else { return nil }
        return model.askStore?.shellStatusSummaries(in: space.id).first {
            guard isForOtherChats else { return $0.lifecycleState != .failed || $0.hasUnread }
            return $0.id != model.presentation.threadID && ($0.lifecycleState == .needsInput || $0.hasUnread)
        }?.lifecycleState
    }

    // MARK: - Body

    var body: some View {
        if let state {
            Circle().fill(ohmAccent).frame(width: 6, height: 6).accessibilityLabel(Text(verbatim: state.title))
        }
    }
}

/// The row that starts a new tab or a new chat, over a list of them.
struct OrbitIPadNewItemRow: View {
    let title: LocalizedStringKey
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: OrbitMobileTabListRow.iconTitleSpacing) {
                Image(systemName: symbol).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    .frame(width: OrbitMobileTabListRow.iconColumnWidth)
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
            }.orbitListRowFrame(leading: OrbitMobileTabListRow.horizontalPadding)
        }.buttonStyle(.plain).tint(.primary)
    }
}

/// A Space's tabs as a native list, in the iPad sidebar.
struct OrbitUnboxedTabListView: View {
    let model: MobileBrowserRootModel
    let space: SpaceModel

    // MARK: - Body

    var body: some View {
        let savedEntries = listed(Self.savedEntries(in: space))
        let currentEntries = listed(Self.entries(in: space.sidebar.section(.current).rows, space: space))
        let selectedTabID = model.browser.shownTab?.id
        ScrollViewReader { scroll in
            List {
                if !space.shownPins.isEmpty, !model.spaceAccess.isLocked(space) {
                    OrbitFavoritesGridView(model: model, onSelect: model.selectTab)
                        .modifier(OrbitMobileBareRow(top: 4, bottom: 6))
                }
                ForEach(savedEntries) { row($0, selectedTabID: selectedTabID) }
                if !savedEntries.isEmpty { sectionSeparatorRow }
                OrbitIPadNewItemRow(title: "New Tab", symbol: "plus", action: model.openNewTabAndSearch)
                    .modifier(OrbitMobileBareRow())
                ForEach(currentEntries) { row($0, selectedTabID: selectedTabID) }
            }.listStyle(.plain).listSectionSpacing(0).scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 0)
                .onAppear {
                    // Back from the chats, the list starts over at its top.
                    guard model.switchesToAgents,
                        let shown = (savedEntries + currentEntries).first(where: { $0.holds(selectedTabID) })
                    else { return }
                    scroll.scrollTo(shown.id)
                }
        }
    }

    // MARK: - Actions - Ordering

    static func orderedTabs(in space: SpaceModel) -> [TabStateModel] {
        allTabs(space.sidebar.section(.saved).rows, in: space) + openTabs(in: space)
    }
    static func openTabs(in space: SpaceModel) -> [TabStateModel] {
        allTabs(space.sidebar.section(.current).rows, in: space)
    }
    static func tabsInside(folder folderID: UUID, in space: SpaceModel) -> [TabStateModel] {
        allTabs(space.sidebar.inside(folderID).rows, in: space)
    }
    static func savedEntries(in space: SpaceModel) -> [OrbitMobileTabListRow.Entry] {
        entries(in: space.sidebar.section(.saved).rows, space: space)
    }
    static func visibleTabs(from rows: [SidebarRow], in space: SpaceModel) -> [TabStateModel] {
        var tabs: [TabStateModel] = []
        for row in rows { appendRowTabs(row, in: space, into: &tabs) }
        return tabs
    }
    private static func allTabs(_ rows: [SidebarRow], in space: SpaceModel) -> [TabStateModel] {
        var tabs: [TabStateModel] = []
        appendAllTabs(rows, in: space, into: &tabs)
        return tabs
    }
    private static func appendAllTabs(_ rows: [SidebarRow], in space: SpaceModel, into tabs: inout [TabStateModel]) {
        for row in rows {
            if row.kind.opensList, let folder = space.folders.model(row.id) {
                appendAllTabs(space.sidebar.inside(folder.id).rows, in: space, into: &tabs)
            } else {
                appendRowTabs(row, in: space, into: &tabs)
            }
        }
    }
    private static func appendRowTabs(_ row: SidebarRow, in space: SpaceModel, into tabs: inout [TabStateModel]) {
        for id in row.members.isEmpty ? [row.id] : row.members {
            if let tab = space.shownTab(id), OrbitMobileTokens.isVisibleMobileTab(tab), tab.placement != .pinned {
                tabs.append(tab)
            }
        }
    }
    private static func entries(in rows: [SidebarRow], space: SpaceModel) -> [OrbitMobileTabListRow.Entry] {
        var result: [OrbitMobileTabListRow.Entry] = []
        appendEntries(rows, in: space, depth: 0, into: &result)
        return result
    }
    private static func appendEntries(
        _ rows: [SidebarRow], in space: SpaceModel, depth: Int, into result: inout [OrbitMobileTabListRow.Entry]
    ) {
        for row in rows {
            result.append(OrbitMobileTabListRow.Entry(row: row, depth: depth))
            guard row.kind.opensList, let folder = space.folders.model(row.id), !folder.isCollapsed else { continue }
            appendEntries(space.sidebar.inside(folder.id).rows, in: space, depth: depth + 1, into: &result)
        }
    }

    /// `entries` without the Agents tab where the switch over the list opens it. One split with a page stays with it.
    private func listed(_ entries: [OrbitMobileTabListRow.Entry]) -> [OrbitMobileTabListRow.Entry] {
        guard model.switchesToAgents else { return entries }
        return entries.filter { entry in
            guard !entry.row.kind.opensList else { return true }
            let tabs = Self.visibleTabs(from: [entry.row], in: space)
            return tabs.isEmpty || tabs.contains { $0.nativeView != .ask }
        }
    }

    // MARK: - Actions - Subviews

    private func row(_ entry: OrbitMobileTabListRow.Entry, selectedTabID: UUID?) -> some View {
        OrbitMobileTabListRow(
            entry: entry, model: model, space: space, selectedTabID: entry.holds(selectedTabID) ? selectedTabID : nil,
            onSelectTab: model.selectTab
        ).equatable().modifier(OrbitMobileBareRow())
    }
    private var sectionSeparatorRow: some View {
        Rectangle().fill(Color(uiColor: .separator)).frame(height: 0.5)
            .padding(.horizontal, OrbitMobileTabListRow.horizontalPadding)
            .allowsHitTesting(false).accessibilityHidden(true).modifier(OrbitMobileBareRow(top: 6, bottom: 6))
    }
}

/// A saved or open tab, a split or a folder as a row, in the iPad sidebar and tab overview.
struct OrbitMobileTabListRow: View, Equatable {
    // MARK: - Types

    struct Entry: Identifiable, Equatable {
        let row: SidebarRow
        let depth: Int
        var id: UUID { row.id }

        func holds(_ tabID: UUID?) -> Bool { tabID.map { row.id == $0 || row.members.contains($0) } == true }
    }

    // MARK: - Static Variables

    fileprivate static let horizontalPadding: CGFloat = 10
    fileprivate static let iconColumnWidth: CGFloat = 18
    fileprivate static let iconTitleSpacing: CGFloat = 10
    fileprivate static let height: CGFloat = 44
    private static let trailingColumnWidth: CGFloat = 18
    private static let nestingIndent: CGFloat = 14
    private static let selectedCornerRadius: CGFloat = 10

    // MARK: - Variables

    let entry: Entry
    let model: MobileBrowserRootModel
    let space: SpaceModel
    let activeTabID: UUID?
    let usesExternalSelection: Bool
    let onSelectTab: (UUID) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var browser: BrowserStore { model.browser }
    private var favicons: FaviconAssets { browser.core.state.favicons }
    private var selectedTabID: UUID? { usesExternalSelection ? activeTabID : browser.shownTab?.id }

    // MARK: - Initializers

    init(entry: Entry, model: MobileBrowserRootModel, space: SpaceModel, onSelectTab: @escaping (UUID) -> Void) {
        self.entry = entry
        self.model = model
        self.space = space
        self.activeTabID = nil
        self.usesExternalSelection = false
        self.onSelectTab = onSelectTab
    }
    init(
        entry: Entry, model: MobileBrowserRootModel, space: SpaceModel, selectedTabID: UUID?,
        onSelectTab: @escaping (UUID) -> Void
    ) {
        self.entry = entry
        self.model = model
        self.space = space
        self.activeTabID = selectedTabID
        self.usesExternalSelection = true
        self.onSelectTab = onSelectTab
    }

    // MARK: - Equatable

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entry == rhs.entry && lhs.activeTabID == rhs.activeTabID
            && lhs.usesExternalSelection == rhs.usesExternalSelection
            && lhs.model === rhs.model && lhs.space === rhs.space
    }

    // MARK: - Body

    var body: some View {
        let row = Group {
            if entry.row.kind.opensList, let folder = space.folders.model(entry.row.id) {
                folderRow(folder, depth: entry.depth)
            } else {
                leafRowView(entry.row, depth: entry.depth)
            }
        }
        if usesExternalSelection {
            row
        } else {
            row
                .frame(maxWidth: OrbitMobileAskConversation.readingWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    // MARK: - Actions - Rows

    private func folderRow(_ folder: FolderStateModel, depth: Int) -> some View {
        Button(action: {
            withAnimation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) {
                _ = browser.setFolderCollapsed(folder.id, in: space.id, isCollapsed: !folder.isCollapsed)
            }
        }) {
            HStack(spacing: Self.iconTitleSpacing) {
                OrbitMobileFolderIcon(folder: folder, space: space)
                    .font(.subheadline.weight(.medium)).frame(width: Self.iconColumnWidth)
                Text(folder.title.isEmpty ? String(localized: "Folder") : folder.title)
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(folder.isCollapsed ? 0 : 90)).frame(width: Self.trailingColumnWidth)
            }.orbitListRowFrame(leading: leadingPadding(depth))
        }.buttonStyle(.plain).tint(.primary)
            .accessibilityValue(folder.isCollapsed ? Text("Collapsed") : Text("Expanded"))
    }
    private func visibleTab(_ id: UUID) -> TabStateModel? {
        guard let tab = space.shownTab(id), OrbitMobileTokens.isVisibleMobileTab(tab) else { return nil }
        return tab
    }
    @ViewBuilder private func leafRowView(_ row: SidebarRow, depth: Int) -> some View {
        if row.kind.groupsTabs {
            let members = row.members.compactMap(visibleTab)
            if members.count > 1 {
                inlineSplitRow(members: members, depth: depth)
            } else if let sole = members.first {
                tabRow(sole, depth: depth)
            }
        } else if let tab = (row.members.first ?? Optional(row.id)).flatMap(visibleTab) {
            tabRow(tab, depth: depth)
        }
    }
    private func inlineSplitRow(members: [TabStateModel], depth: Int) -> some View {
        let isGroupActive = members.contains { $0.id == selectedTabID }
        return HStack(spacing: 0) {
            ForEach(members.indices, id: \.self) { idx in
                let member = members[idx]
                let isFocused = member.id == selectedTabID
                Button(action: { onSelectTab(member.id) }) {
                    tabContent(member, minSpacing: 0).orbitListRowFrame(
                        leading: idx == 0 ? leadingPadding(depth) : 8,
                        trailing: idx == members.count - 1 ? Self.horizontalPadding : 8
                    ).background(ground(isFocused ? .selected : .idle, radiusOffset: -2))
                }.buttonStyle(.plain).accessibilityAddTraits(isFocused ? [.isButton, .isSelected] : .isButton)
                    .contextMenu { tabContextMenu(for: member) }
                if idx < members.count - 1 {
                    Rectangle().fill(Color(uiColor: .separator)).frame(width: 0.5, height: Self.height * 0.55)
                }
            }
        }.background(ground(isGroupActive ? .hovered : .idle))
    }
    private func tabRow(_ tab: TabStateModel, depth: Int) -> some View {
        let isActive = tab.id == selectedTabID
        let canClose = !tab.placement.isDurable
        let showsClose = isActive && canClose
        let title = tabTitle(tab)
        return HStack(spacing: 0) {
            Button(action: { onSelectTab(tab.id) }) {
                tabContent(tab, minSpacing: 4, title: title).orbitListRowFrame(
                    leading: leadingPadding(depth), trailing: showsClose ? 4 : Self.horizontalPadding)
            }.buttonStyle(.plain).accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
            if showsClose {
                Button(action: { model.closeTab(tab.id) }) {
                    Image(systemName: "xmark").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(width: Self.height, height: Self.height).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(Text("Close \(title)"))
            }
        }.background(ground(isActive ? .selected : .idle))
            .contextMenu { tabContextMenu(for: tab) }
            .swipeActions(edge: .trailing, allowsFullSwipe: canClose) {
                if canClose { Button("Close", systemImage: "xmark", role: .destructive) { model.closeTab(tab.id) } }
                Button(
                    tab.placement == .pinned ? "Unpin" : "Pin",
                    systemImage: tab.placement == .pinned ? "pin.slash" : "pin"
                ) { _ = try? browser.togglePin(tab.id) }.tint(Color(uiColor: .systemGray))
            }
    }
    private func tabContent(_ tab: TabStateModel, minSpacing: CGFloat, title: String? = nil) -> some View {
        HStack(spacing: Self.iconTitleSpacing) {
            OrbitMobileTabFavicon(tab: tab, favicons: favicons, size: Self.iconColumnWidth, cornerRadius: 4)
                .frame(width: Self.iconColumnWidth)
            Text(title ?? tabTitle(tab)).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
            Spacer(minLength: minSpacing)
        }
    }
    private func ground(_ state: OrbitRowGround.State, radiusOffset: CGFloat = 0) -> some View {
        OrbitRowGround(state: state, radius: Self.selectedCornerRadius + radiusOffset)
    }
    private func leadingPadding(_ depth: Int) -> CGFloat {
        Self.horizontalPadding + CGFloat(depth) * Self.nestingIndent
    }
    private func tabTitle(_ tab: TabStateModel) -> String { model.shellTabTitle(for: tab) }
    private func tabContextMenu(for tab: TabStateModel) -> some View {
        Group { OrbitMobileTabMenu(tab: tab, model: model, isInList: true, offersSplit: model.isWide) }
            .labelStyle(.titleAndIcon)
    }
}

extension MobileBrowserRootModel {
    // MARK: - Variables

    /// Whether an iPad's sidebar can show this Space's agents in place of its tabs. A wide iPhone keeps their tab.
    var switchesToAgents: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && OhmAIFeatures.shared.isEnabled && !browser.isPrivateBrowsing
            && !selectedSpaceIsLocked
    }

    /// Whether the Space shows its Agents tab, and no page beside it.
    var showsAgentsAlone: Bool {
        switchesToAgents && browser.shownTab?.nativeView == .ask && presentedSplitMembers.count < 2
    }

    // MARK: - Actions - Tabs and Agents

    /// Shows the Space's Agents tab by itself.
    func showAgents() {
        openAskTab()
        guard presentedSplitMembers.count > 1, let tab = browser.shownTab, tab.nativeView == .ask else { return }
        separateSplit(containing: tab.id)
    }

    /// Goes from the Agents tab back to the page this window came from, or else the Space's latest, or a new tab.
    func showLastPage() {
        guard let space = browser.shownSpace, !selectedSpaceIsLocked else { return }
        let origin = askPageReturn.flatMap { $0.spaceID == space.id ? space.shownTab($0.tabID) : nil }
        let latest = space.tabs.models
            .filter { $0.placement != .agent && ($0.surface == .webPage || OrbitMobileTokens.isStartSurface($0)) }
            .max { $0.lastActivatedAt < $1.lastActivatedAt }
        guard let tab = origin ?? latest else { return openNewTab() }
        selectTab(tab.id)
        followSelection()
        // The switch is the way back to the chat.
        chatTabReturn = nil
    }

    // MARK: - Actions - Moving Tabs

    /// The open Spaces that `tab`, which the shown one holds, can move to.
    func moveDestinations(for tab: TabStateModel) -> [SpaceModel] {
        guard !browser.isPrivateBrowsing, let space = browser.shownSpace else { return [] }
        let source = BrowserSpaceRuntimeAssignment(space: space)
        return browser.availableTabMoveDestinationSpaces(from: source, accessController: spaceAccess).filter {
            browser.canMoveTab(tab.id, matching: source, into: BrowserSpaceRuntimeAssignment(space: $0))
        }
    }

    /// Moves a tab of the shown Space to `destination`, unless either locked while the menu was open.
    func moveTab(_ tabID: UUID, to destination: SpaceModel) {
        guard let space = browser.shownSpace, !selectedSpaceIsLocked, !spaceAccess.isLocked(destination),
            browser.moveTab(
                tabID, matching: BrowserSpaceRuntimeAssignment(space: space),
                into: BrowserSpaceRuntimeAssignment(space: destination))
        else { return }
        synchronizeSelection()
    }

    // MARK: - Actions - Titles

    /// Tab title backed by `AskSessionStore.shellOfferedTitle` so streaming deltas never invalidate shell rows or overview cells.
    func shellTabTitle(for tab: TabStateModel) -> String {
        guard tab.nativeView == .ask else { return OrbitMobileTokens.title(for: tab, chat: nil) }
        guard !browser.isPrivateBrowsing, let askStore, let id = presentation.threadID else {
            return String(localized: "Agents")
        }
        let hasLocked = browser.core.state.workspaces.values.contains {
            $0.spaces.models.contains(where: spaceAccess.isLocked)
        }
        return askStore.shellOfferedTitle(for: id, in: browser.shownSpace?.id, hasLockedSpace: hasLocked)
            ?? String(localized: "Agents")
    }
}

extension View {
    fileprivate func orbitListRowFrame(
        leading: CGFloat, trailing: CGFloat = OrbitMobileTabListRow.horizontalPadding
    ) -> some View {
        padding(.leading, leading).padding(.trailing, trailing)
            .frame(maxWidth: .infinity, minHeight: OrbitMobileTabListRow.height, alignment: .leading)
            .contentShape(Rectangle())
    }
}

/// A row that is all its own content, with none of the list's look.
private struct OrbitMobileBareRow: ViewModifier {
    static let horizontalInset: CGFloat = 12
    var top: CGFloat = 1
    var bottom: CGFloat = 1

    func body(content: Content) -> some View {
        content.listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(
            EdgeInsets(top: top, leading: Self.horizontalInset, bottom: bottom, trailing: Self.horizontalInset))
    }
}
