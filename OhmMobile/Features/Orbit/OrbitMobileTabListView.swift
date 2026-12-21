import SwiftUI

/// Native SwiftUI `Picker` of Spaces with symbol (or lock icon when locked).
struct OrbitSpacePicker: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel

    private var selection: Binding<UUID> {
        Binding(
            get: { model.browser.shownSpace?.id ?? model.browser.selectedSpaceID },
            set: { id in
                guard id != (model.browser.shownSpace?.id ?? model.browser.selectedSpaceID) else { return }
                model.selectSpace(id)
            }
        )
    }

    // MARK: - Body

    var body: some View {
        Picker("Spaces", selection: selection) {
            ForEach(model.browser.spaceModels) { space in
                Label(
                    space.settings.name,
                    systemImage: model.spaceAccess.isLocked(space)
                        ? "lock.fill"
                        : (space.settings.symbol.isEmpty ? "circle.fill" : space.settings.symbol)
                )
                .tag(space.id)
            }
        }
    }
}

/// Space Picker pill menu for switching isolated Spaces and profiles.
struct OrbitSpacePickerButton: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    var onOpenSettings: (() -> Void)? = nil
    var onTogglePrivateBrowsing: (() -> Void)? = nil

    private var currentSpace: SpaceModel? { model.browser.shownSpace }

    // MARK: - Body

    var body: some View {
        Menu {
            OrbitSpacePicker(model: model)

            if onTogglePrivateBrowsing != nil || onOpenSettings != nil {
                Section {
                    if let onTogglePrivateBrowsing {
                        Button(
                            model.browser.isPrivateBrowsing ? "Exit Private Browsing" : "Private Browsing",
                            systemImage: model.browser.isPrivateBrowsing ? "xmark.circle" : "hand.raised",
                            action: onTogglePrivateBrowsing
                        )
                    }
                    if let onOpenSettings {
                        Button("Settings", systemImage: "gearshape", action: onOpenSettings)
                    }
                }
            }
        } label: {
            Label(
                currentSpace?.settings.name ?? String(localized: "Space"),
                systemImage: model.browser.isPrivateBrowsing ? "hand.raised" : "square.grid.2x2"
            )
            .lineLimit(1)
        }
        .accessibilityLabel(Text("Switch Space"))
    }
}

/// Shared context menu for tabs across iPhone, iPad, and Tab Overview.
/// All copied and shared URLs pass through Super Copy (`browser.core.linkToCopy(_:title:)`).
struct OrbitMobileTabMenu: View {
    // MARK: - Variables

    let tab: TabStateModel
    let model: MobileBrowserRootModel
    var onAskAboutPage: (() -> Void)? = nil
    var onFindOnPage: (() -> Void)? = nil
    var onSplitWithTab: ((UUID) -> Void)? = nil

    static func adBlockerAction(for blockingSwitch: SiteContentBlockingSwitch) -> (title: String, systemImage: String) {
        (blockingSwitch.menuTitle, blockingSwitch.menuSystemImage)
    }

    // MARK: - Body

    var body: some View {
        if let space = model.browser.shownSpace {
            Self.menuItems(
                tab: tab,
                space: space,
                browser: model.browser,
                pages: model.pages,
                spaceAccess: model.spaceAccess,
                onAskAboutPage: onAskAboutPage,
                onFindOnPage: onFindOnPage,
                onReloadOrStop: {
                    if tab.id == model.browser.shownTab?.id, let activePage = model.pages.activePage {
                        activePage.reloadOrStop()
                    } else {
                        model.reloadTab(tab.id)
                    }
                },
                onSplitWithTab: onSplitWithTab.map { action in { action(tab.id) } },
                onSeparateSplit: { _ = model.separateSplit(containing: tab.id) },
                onToggleAdBlocker: { blockingSwitch in
                    Task { await model.toggleAdBlocker(blockingSwitch, for: tab.id) }
                },
                onCloseTab: { model.closeTab(tab.id) }
            )
        }
    }

    @ViewBuilder
    fileprivate static func menuItems(
        tab: TabStateModel,
        space: SpaceModel,
        browser: BrowserStore,
        pages: MobileBrowserPageStore,
        spaceAccess: BrowserSpaceAccessController,
        onAskAboutPage: (() -> Void)?,
        onFindOnPage: (() -> Void)?,
        onReloadOrStop: (() -> Void)?,
        onSplitWithTab: (() -> Void)?,
        onSeparateSplit: @escaping () -> Void,
        onToggleAdBlocker: @escaping (SiteContentBlockingSwitch) -> Void,
        onCloseTab: (() -> Void)?
    ) -> some View {
        let isShownTab = tab.id == browser.shownTab?.id
        let isLoading = isShownTab && pages.activePage?.live.isLoading == true
        let resolvedURL: URL? =
            tab.surface == .webPage
            ? ((isShownTab ? pages.activePage?.live.displayURL : nil) ?? tab.url.flatMap(URL.init(string:)))
            : nil
        let liveDocumentURL: URL? = {
            guard tab.surface == .webPage else { return nil }
            if let page = pages.activePage, page.tabID == tab.id { return page.live.documentURL }
            let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
            return pages.residentPage(matching: assignment)?.live.documentURL ?? tab.url.flatMap(URL.init(string:))
        }()
        let pageTitle = isShownTab ? (pages.activePage?.live.title ?? tab.displayTitle) : tab.displayTitle
        let copiedLink = resolvedURL.map { browser.core.linkToCopy($0, title: pageTitle) }

        Button(
            tab.placement == .pinned ? "Unpin Favorite" : "Pin to Favorites",
            systemImage: tab.placement == .pinned ? "pin.slash" : "pin"
        ) {
            _ = try? browser.togglePin(tab.id)
        }

        if tab.surface == .webPage {
            Button("Duplicate Tab", systemImage: "plus.square.on.square") {
                _ = browser.duplicateTab(tab.id, in: space.id)
                pages.select()
            }
        }

        if tab.surface == .webPage, !browser.isPrivateBrowsing, resolvedURL != nil, let onAskAboutPage {
            Button("Ask about Page", systemImage: "sparkle", action: onAskAboutPage)
        }

        if let copied = copiedLink, let cleanURL = copied.url {
            ShareLink(item: cleanURL) {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
            Button("Copy Link", systemImage: "doc.on.doc") {
                BrowserPageLinkClipboard.copy(copied)
            }
        }

        if tab.surface == .webPage,
            let liveDocumentURL,
            let blockingSwitch = SiteContentBlockingSwitch(core: browser.core, spaceID: space.id, url: liveDocumentURL)
        {
            let action = adBlockerAction(for: blockingSwitch)
            Button(action.title, systemImage: action.systemImage) { onToggleAdBlocker(blockingSwitch) }
        }

        if tab.surface == .webPage, let onFindOnPage {
            Button("Find on Page", systemImage: "magnifyingglass", action: onFindOnPage)
        }

        if tab.surface == .webPage, let onReloadOrStop {
            Button(
                isLoading ? "Stop Loading" : "Reload",
                systemImage: isLoading ? "xmark" : "arrow.clockwise",
                action: onReloadOrStop
            )
        }

        if let onSplitWithTab,
            browser.canSplitTabWithSelectedTab(tab.id, matching: BrowserSpaceRuntimeAssignment(space: space))
        {
            Button("Split with Current Tab", systemImage: "rectangle.split.2x1", action: onSplitWithTab)
        }

        if tab.splitGroupID != nil,
            !spaceAccess.isLocked(space),
            !isShownTab || browser.allows(.separateSplitTabs)
        {
            Button("Separate Tabs", systemImage: "rectangle.split.2x1.slash", action: onSeparateSplit)
        }

        if !tab.placement.isDurable, let onCloseTab {
            Divider()
            Button("Close Tab", systemImage: "xmark", role: .destructive, action: onCloseTab)
        }
    }
}

/// Rounded Favorites tile grid shown only when pinned favorites exist.
struct OrbitFavoritesGridView: View {
    // MARK: - Variables

    let favorites: [TabStateModel]
    let selectedTabID: UUID?
    let favicons: FaviconAssets
    let onSelect: (UUID) -> Void
    let onUnpin: (UUID) -> Void
    var columnCount: Int = 2

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 6), count: max(1, columnCount))
    }

    // MARK: - Body

    var body: some View {
        if !favorites.isEmpty {
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(favorites) { tab in
                    let isSelected = tab.id == selectedTabID
                    Button {
                        onSelect(tab.id)
                    } label: {
                        OrbitMobileTabFavicon(tab: tab, favicons: favicons, size: 20, cornerRadius: 4)
                            .orbitSidebarFavoriteTileChrome(
                                cornerRadius: OrbitMobileTokens.ipadFavoriteTileRadius,
                                height: OrbitMobileTokens.ipadFavoriteTileHeight,
                                fill: isSelected
                                    ? Color(uiColor: .secondarySystemFill)
                                    : Color(uiColor: .tertiarySystemFill),
                                activeRim: isSelected ? Color(uiColor: .separator) : nil
                            )
                    }
                    .buttonStyle(OrbitFavoriteTileButtonStyle(pressedScale: 0.97))
                    .contextMenu {
                        Button("Unpin Favorite", systemImage: "pin.slash") { onUnpin(tab.id) }
                    }
                    .accessibilityLabel(Text(tab.displayTitle))
                }
            }
        }
    }
}

/// The same native list backs the iPhone tab sheet and the iPad sidebar.
struct OrbitUnboxedTabListView: View {
    // MARK: - Types

    private struct FlattenedEntry: Identifiable {
        let row: SidebarRow
        let depth: Int
        var id: UUID { row.id }
    }

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let space: SpaceModel
    let rowHeight: CGFloat
    var isSidebar: Bool = false
    var pinnedTabs: [TabStateModel] = []
    var favoritesColumns: Int = 3
    let onSelectTab: (UUID) -> Void
    let onCloseTab: (UUID) -> Void
    let onNewTab: () -> Void
    var onSplitWithTab: ((UUID) -> Void)? = nil
    var onAskAboutPage: ((TabStateModel) -> Void)? = nil
    var onFindOnPage: ((TabStateModel) -> Void)? = nil
    let onToggleAdBlockerForTab: (TabStateModel, SiteContentBlockingSwitch) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

    private var browser: BrowserStore { model.browser }
    private var pages: MobileBrowserPageStore { model.pages }
    private var favicons: FaviconAssets { browser.core.state.favicons }
    private var selectedTabID: UUID? { browser.shownTab?.id }
    private var savedRows: [SidebarRow] { space.sidebar.section(.saved).rows }
    private var currentRows: [SidebarRow] { space.sidebar.section(.current).rows }
    private var rowInsets: EdgeInsets { EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 6) }

    // MARK: - Body

    var body: some View {
        let lockedSpaceIDs = model.lockedSpaceIDs
        let list = List {
            if !pinnedTabs.isEmpty, !model.spaceAccess.isLocked(space) {
                Section {
                    OrbitFavoritesGridView(
                        favorites: pinnedTabs,
                        selectedTabID: selectedTabID,
                        favicons: favicons,
                        onSelect: onSelectTab,
                        onUnpin: { id in _ = try? browser.togglePin(id) },
                        columnCount: favoritesColumns
                    )
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 6, trailing: 6))
                }
            }

            if !savedRows.isEmpty {
                Section {
                    ForEach(savedRows) { row in
                        sidebarRowView(row, lockedSpaceIDs: lockedSpaceIDs)
                    }
                }
            }

            Section {
                if isSidebar {
                    Button("New Tab", systemImage: "plus", action: onNewTab)
                }

                ForEach(currentRows) { row in
                    sidebarRowView(row, lockedSpaceIDs: lockedSpaceIDs)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, rowHeight)

        if isSidebar {
            list.listStyle(.sidebar)
        } else {
            list.listStyle(.insetGrouped)
                .overlay {
                    if pinnedTabs.isEmpty && savedRows.isEmpty && currentRows.isEmpty {
                        ContentUnavailableView("No Open Tabs", systemImage: "square.on.square")
                    }
                }
        }
    }

    // MARK: - Row Ordering Helpers

    static func flattenRows(in space: SpaceModel) -> [SidebarRow] {
        flattenSidebarRows(space.sidebar.section(.saved).rows, in: space, includeCollapsedFolders: true)
            + flattenSidebarRows(space.sidebar.section(.current).rows, in: space, includeCollapsedFolders: true)
    }

    static func orderedTabs(in space: SpaceModel) -> [TabStateModel] {
        visibleTabs(from: flattenRows(in: space), in: space)
    }

    static func tabsInside(folder folderID: UUID, in space: SpaceModel) -> [TabStateModel] {
        visibleTabs(
            from: flattenSidebarRows(space.sidebar.inside(folderID).rows, in: space, includeCollapsedFolders: true),
            in: space
        )
    }

    static func visibleTabs(from rows: [SidebarRow], in space: SpaceModel) -> [TabStateModel] {
        rows.flatMap { row -> [TabStateModel] in
            let ids = row.members.isEmpty ? [row.id] : row.members
            return ids.compactMap { id in
                guard let tab = space.shownTab(id),
                    OrbitMobileTokens.isVisibleMobileTab(tab),
                    tab.placement != .pinned
                else { return nil }
                return tab
            }
        }
    }

    private static func flattenSidebarRows(
        _ rows: [SidebarRow], in space: SpaceModel, includeCollapsedFolders: Bool
    ) -> [SidebarRow] {
        flattenedEntries(rows, in: space, depth: 0, includeCollapsedFolders: includeCollapsedFolders)
            .filter { !($0.row.kind.opensList && space.folders.model($0.row.id) != nil) }
            .map(\.row)
    }

    private static func flattenedEntries(
        _ rows: [SidebarRow], in space: SpaceModel, depth: Int, includeCollapsedFolders: Bool
    ) -> [FlattenedEntry] {
        rows.flatMap { row -> [FlattenedEntry] in
            var result = [FlattenedEntry(row: row, depth: depth)]
            if row.kind.opensList, let folder = space.folders.model(row.id),
                includeCollapsedFolders || !folder.isCollapsed
            {
                result.append(
                    contentsOf: flattenedEntries(
                        space.sidebar.inside(folder.id).rows,
                        in: space,
                        depth: depth + 1,
                        includeCollapsedFolders: includeCollapsedFolders
                    )
                )
            }
            return result
        }
    }

    // MARK: - Subviews

    @ViewBuilder
    private func sidebarRowView(_ row: SidebarRow, lockedSpaceIDs: Set<UUID>) -> some View {
        if row.kind.opensList, let folder = space.folders.model(row.id) {
            folderDisclosure(folder, lockedSpaceIDs: lockedSpaceIDs)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(rowInsets)
        } else {
            leafRowView(row, depth: 0, lockedSpaceIDs: lockedSpaceIDs)
        }
    }

    private func folderDisclosure(_ folder: FolderStateModel, lockedSpaceIDs: Set<UUID>) -> some View {
        let isExpanded = Binding(
            get: { !folder.isCollapsed },
            set: { expanded in
                withAnimation(reduceMotion ? nil : OrbitMobileTokens.drawerSpring) {
                    browser.setFolderCollapsed(folder.id, in: space.id, isCollapsed: !expanded)
                }
            }
        )
        let children = Self.flattenedEntries(
            space.sidebar.inside(folder.id).rows, in: space, depth: 0, includeCollapsedFolders: false
        )
        return DisclosureGroup(isExpanded: isExpanded) {
            ForEach(children) { entry in
                if entry.row.kind.opensList, let nested = space.folders.model(entry.row.id) {
                    Button {
                        withAnimation(reduceMotion ? nil : OrbitMobileTokens.drawerSpring) {
                            browser.setFolderCollapsed(nested.id, in: space.id, isCollapsed: !nested.isCollapsed)
                        }
                    } label: {
                        HStack(spacing: 7) {
                            folderLabel(nested)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .rotationEffect(.degrees(nested.isCollapsed ? 0 : 90))
                        }
                        .padding(.leading, CGFloat(entry.depth) * 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(nested.isCollapsed ? Text("Collapsed") : Text("Expanded"))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(rowInsets)
                } else {
                    leafRowView(entry.row, depth: entry.depth, lockedSpaceIDs: lockedSpaceIDs)
                }
            }
        } label: {
            folderLabel(folder)
        }
        .tint(.secondary)
    }

    private func folderLabel(_ folder: FolderStateModel) -> some View {
        HStack(spacing: 7) {
            Image(systemName: folder.isCollapsed ? "folder" : "folder.fill")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(folder.title.isEmpty ? String(localized: "Folder") : folder.title)
                .font(.system(size: rowHeight > 32 ? 14 : 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .frame(minHeight: rowHeight)
    }

    @ViewBuilder
    private func leafRowView(_ row: SidebarRow, depth: Int, lockedSpaceIDs: Set<UUID>) -> some View {
        if row.kind.groupsTabs {
            let members = row.members.compactMap { space.shownTab($0) }.filter(OrbitMobileTokens.isVisibleMobileTab)
            if members.count > 1 {
                inlineSplitRow(members: members, lockedSpaceIDs: lockedSpaceIDs)
                    .padding(.leading, CGFloat(depth) * 14)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(rowInsets)
            } else if let sole = members.first {
                tabRow(sole, lockedSpaceIDs: lockedSpaceIDs).padding(.leading, CGFloat(depth) * 14)
            }
        } else if let tabID = row.members.first ?? Optional(row.id),
            let tab = space.shownTab(tabID),
            OrbitMobileTokens.isVisibleMobileTab(tab)
        {
            tabRow(tab, lockedSpaceIDs: lockedSpaceIDs).padding(.leading, CGFloat(depth) * 14)
        }
    }

    private func inlineSplitRow(members: [TabStateModel], lockedSpaceIDs: Set<UUID>) -> some View {
        let isGroupActive = members.contains { $0.id == selectedTabID }
        return HStack(spacing: 0) {
            ForEach(Array(members.enumerated()), id: \.element.id) { idx, member in
                let isFocused = member.id == selectedTabID
                Button {
                    onSelectTab(member.id)
                } label: {
                    HStack(spacing: 6) {
                        OrbitMobileTabFavicon(tab: member, favicons: favicons, size: 16, cornerRadius: 4)
                        Text(tabTitle(member, lockedSpaceIDs: lockedSpaceIDs))
                            .font(.system(size: rowHeight > 32 ? 13 : 12.5, weight: isFocused ? .medium : .regular))
                            .foregroundStyle(isFocused ? .primary : .secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 7)
                    .frame(maxWidth: .infinity)
                    .frame(height: rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu { tabContextMenu(for: member) }

                if idx < members.count - 1 {
                    Rectangle().fill(Color(uiColor: .separator)).frame(width: 0.5, height: rowHeight * 0.55)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isGroupActive ? Color(uiColor: .tertiarySystemFill) : .clear)
        )
    }

    @ViewBuilder
    private func tabRow(_ tab: TabStateModel, lockedSpaceIDs: Set<UUID>) -> some View {
        let isActive = tab.id == selectedTabID
        let canClose = !tab.placement.isDurable
        let title = tabTitle(tab, lockedSpaceIDs: lockedSpaceIDs)

        return HStack(spacing: 8) {
            Button {
                onSelectTab(tab.id)
            } label: {
                HStack(spacing: 8) {
                    OrbitMobileTabFavicon(tab: tab, favicons: favicons, size: 18, cornerRadius: 4)
                    Text(title)
                        .font(.body)
                        .foregroundStyle(isActive ? .primary : .secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                }
                .frame(minHeight: rowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)

            if isActive, canClose {
                Button {
                    onCloseTab(tab.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle().inset(by: -11))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Close \(title)"))
            }
        }
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isActive ? Color(uiColor: .tertiarySystemFill) : .clear)
        )
        .contextMenu { tabContextMenu(for: tab) }
        .swipeActions(edge: .trailing, allowsFullSwipe: canClose) {
            if canClose {
                Button("Close", systemImage: "xmark", role: .destructive) { onCloseTab(tab.id) }
            }
            Button(
                tab.placement == .pinned ? "Unpin" : "Pin",
                systemImage: tab.placement == .pinned ? "pin.slash" : "pin"
            ) {
                _ = try? browser.togglePin(tab.id)
            }
            .tint(Color.accentColor)
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(rowInsets)

    }

    private func tabContextMenu(for tab: TabStateModel) -> some View {
        let isActive = tab.id == selectedTabID
        return OrbitMobileTabMenu.menuItems(
            tab: tab,
            space: space,
            browser: browser,
            pages: pages,
            spaceAccess: model.spaceAccess,
            onAskAboutPage: onAskAboutPage.map { action in { action(tab) } },
            onFindOnPage: isActive ? onFindOnPage.map { action in { action(tab) } } : nil,
            onReloadOrStop: { if isActive { pages.activePage?.reloadOrStop() } else { model.reloadTab(tab.id) } },
            onSplitWithTab: onSplitWithTab.map { action in { action(tab.id) } },
            onSeparateSplit: { model.separateSplit(containing: tab.id) },
            onToggleAdBlocker: { onToggleAdBlockerForTab(tab, $0) },
            onCloseTab: { onCloseTab(tab.id) }
        )
    }

    private func tabTitle(_ tab: TabStateModel, lockedSpaceIDs: Set<UUID>) -> String {
        OrbitMobileTokens.title(for: tab, ohm: ohm, core: browser.core, lockedSpaceIDs: lockedSpaceIDs)
    }
}

/// Horizontal swipe-to-step-Spaces modifier for mobile sheet headers.
private struct OrbitSpaceHeaderSwipeModifier: ViewModifier {
    let browser: BrowserStore
    let onSelectSpace: (UUID) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var dragOffset: CGFloat = 0
    @State private var swipeHapticCount = 0

    private static let commitThreshold: CGFloat = 44
    private static let predictedThreshold: CGFloat = 110

    private func adjacentSpaceID(direction: Int) -> UUID? {
        let spaces = browser.spaceModels
        let currentID = browser.shownSpace?.id ?? browser.selectedSpaceID
        guard spaces.count > 1,
            let index = spaces.firstIndex(where: { $0.id == currentID }),
            spaces.indices.contains(index + direction)
        else { return nil }
        return spaces[index + direction].id
    }

    func body(content: Content) -> some View {
        content
            .offset(x: reduceMotion ? 0 : dragOffset)
            .animation(reduceMotion ? nil : OrbitMobileTokens.pillSpring, value: dragOffset)
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 16)
                    .updating($dragOffset) { value, state, transaction in
                        let dx = value.translation.width
                        guard abs(dx) > abs(value.translation.height) * 1.35, browser.spaceModels.count > 1 else {
                            return
                        }
                        transaction.disablesAnimations = true
                        let dir = dx < 0 ? 1 : -1
                        state =
                            adjacentSpaceID(direction: dir) != nil
                            ? max(-36, min(36, dx * 0.4))
                            : (dx < 0 ? -1 : 1) * 12 * tanh(abs(dx) / 52)
                    }
                    .onEnded { value in
                        let dx = value.translation.width
                        let pdx = value.predictedEndTranslation.width
                        guard abs(dx) > abs(value.translation.height) * 1.35,
                            abs(dx) >= Self.commitThreshold || abs(pdx) >= Self.predictedThreshold,
                            let targetID = adjacentSpaceID(direction: (abs(pdx) > abs(dx) ? pdx : dx) < 0 ? 1 : -1)
                        else { return }
                        swipeHapticCount += 1
                        onSelectSpace(targetID)
                    }
            )
            .sensoryFeedback(.selection, trigger: swipeHapticCount)
    }
}

extension View {
    func orbitSpaceHeaderSwipe(browser: BrowserStore, onSelectSpace: @escaping (UUID) -> Void) -> some View {
        modifier(OrbitSpaceHeaderSwipeModifier(browser: browser, onSelectSpace: onSelectSpace))
    }
}
