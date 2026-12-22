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

    static func symbolName(for space: SpaceModel, isLocked: Bool) -> String {
        isLocked ? "lock.fill" : (space.settings.symbol.isEmpty ? "circle.fill" : space.settings.symbol)
    }

    // MARK: - Body

    var body: some View {
        Picker("Spaces", selection: selection) {
            ForEach(model.browser.spaceModels) { space in
                Label(
                    space.settings.name,
                    systemImage: Self.symbolName(for: space, isLocked: model.spaceAccess.isLocked(space))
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

            Section {
                Button("History", systemImage: "clock") { model.send(.present(.history)) }
                Button("Archive", systemImage: "archivebox") { model.send(.present(.archive)) }
            }
            .disabled(model.selectedSpaceIsLocked)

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
                            .disabled(model.selectedSpaceIsLocked)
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
        .accessibilityValue(
            model.browser.isPrivateBrowsing
                ? Text("Private Browsing")
                : Text(currentSpace?.settings.name ?? String(localized: "Space"))
        )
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
                onHideElements: model.canHideElements ? { model.hideElements() } : nil,
                onShowAdBlocker: { model.send(.present(.adBlocker)) },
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
        onHideElements: (() -> Void)? = nil,
        onShowAdBlocker: (() -> Void)? = nil,
        onReloadOrStop: (() -> Void)?,
        onSplitWithTab: (() -> Void)?,
        onSeparateSplit: @escaping () -> Void,
        onToggleAdBlocker: @escaping (SiteContentBlockingSwitch) -> Void,
        onCloseTab: (() -> Void)?
    ) -> some View {
        let isShownTab = tab.id == browser.shownTab?.id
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

        let page = isShownTab ? pages.activePage : nil

        // Safari's order: reading, sharing, the page, then the tab.
        if let page, page.readerModeState.canToggle {
            Section {
                Button(action: page.toggleReaderMode) {
                    Label {
                        Text(page.readerModeState.actionTitle)
                    } icon: {
                        Image(systemName: "text.page")
                    }
                }
            }
        }

        Section {
            if let copied = copiedLink, let cleanURL = copied.url {
                ShareLink(item: cleanURL) { Label("Share", systemImage: "square.and.arrow.up") }
                Button("Copy Link", systemImage: "doc.on.doc") { BrowserPageLinkClipboard.copy(copied) }
            }
            Button(
                tab.placement == .pinned ? "Unpin Favorite" : "Pin to Favorites",
                systemImage: tab.placement == .pinned ? "star.slash" : "star"
            ) {
                _ = try? browser.togglePin(tab.id)
            }
        }

        if tab.surface == .webPage {
            Section {
                if let page, !page.readerModeState.isActive {
                    BrowserTranslationMenuItem(translation: page.translation)
                }
                if let onFindOnPage {
                    Button("Find on Page", systemImage: "text.page.badge.magnifyingglass", action: onFindOnPage)
                }
                if let page {
                    Menu("Page Zoom", systemImage: "plus.magnifyingglass") {
                        Button("Zoom In", systemImage: "plus.magnifyingglass") { page.zoomIn() }
                        Button("Actual Size", systemImage: "1.magnifyingglass") { page.resetZoom() }
                        Button("Zoom Out", systemImage: "minus.magnifyingglass") { page.zoomOut() }
                    }
                }
                if let liveDocumentURL,
                    let blocking = SiteContentBlockingSwitch(
                        core: browser.core, spaceID: space.id, url: liveDocumentURL)
                {
                    blockingItems(
                        blocking, onHideElements: page == nil ? nil : onHideElements,
                        onShowAdBlocker: page == nil ? nil : onShowAdBlocker, onToggle: onToggleAdBlocker)
                }
                if !browser.isPrivateBrowsing, resolvedURL != nil, let onAskAboutPage {
                    Button("Ask about Page", systemImage: "sparkles", action: onAskAboutPage)
                }
            }
        }

        Section {
            if tab.surface == .webPage {
                Button("Duplicate Tab", systemImage: "plus.square.on.square") {
                    _ = browser.duplicateTab(tab.id, in: space.id)
                    pages.select()
                }
                if !isShownTab, let onReloadOrStop {
                    Button("Reload", systemImage: "arrow.clockwise", action: onReloadOrStop)
                }
            }
            if let onSplitWithTab,
                browser.canSplitTabWithSelectedTab(tab.id, matching: BrowserSpaceRuntimeAssignment(space: space))
            {
                Button("Split with Current Tab", systemImage: "rectangle.split.2x1", action: onSplitWithTab)
            }
            if tab.splitGroupID != nil, !spaceAccess.isLocked(space), !isShownTab || browser.allows(.separateSplitTabs)
            {
                Button("Separate Tabs", systemImage: "rectangle.split.2x1.slash", action: onSeparateSplit)
            }
            if !tab.placement.isDurable, let onCloseTab {
                Button("Close Tab", systemImage: "xmark", role: .destructive, action: onCloseTab)
            }
        }
    }

    /// The page on screen leads to all the Ad Blocker did there, and any other
    /// tab only switches it for its site.
    @ViewBuilder
    private static func blockingItems(
        _ blocking: SiteContentBlockingSwitch,
        onHideElements: (() -> Void)?,
        onShowAdBlocker: (() -> Void)?,
        onToggle: @escaping (SiteContentBlockingSwitch) -> Void
    ) -> some View {
        if let onShowAdBlocker {
            if let onHideElements {
                Button("Hide Elements", systemImage: "eye.slash", action: onHideElements)
            }
            Button("Ad Blocker", systemImage: "shield.lefthalf.filled", action: onShowAdBlocker)
        } else {
            Button(blocking.menuTitle, systemImage: blocking.menuSystemImage) { onToggle(blocking) }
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
                                height: max(44, OrbitMobileTokens.ipadFavoriteTileHeight),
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
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }
}

/// A Space's tabs: a native list in the iPad sidebar, and cards with the saved
/// tabs under them in the iPhone tab overview.
struct OrbitUnboxedTabListView: View {
    // MARK: - Types

    private struct FlattenedEntry: Identifiable {
        let row: SidebarRow
        let depth: Int
        var id: UUID { row.id }
    }

    // MARK: - Static Variables

    private static let listHorizontalInset: CGFloat = 12
    private static let rowHorizontalPadding: CGFloat = 10
    private static let iconColumnWidth: CGFloat = 18
    private static let iconTitleSpacing: CGFloat = 10
    private static let trailingColumnWidth: CGFloat = 18
    private static let nestingIndent: CGFloat = 14
    private static let selectedCornerRadius: CGFloat = 8

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let space: SpaceModel
    let rowHeight: CGFloat
    var isSidebar: Bool = false
    var pinnedTabs: [TabStateModel] = []
    var favoritesColumns: Int = 3
    /// Told where the cards are, for the page to shrink into its own.
    var cardFrames: OrbitMobileCardFrames? = nil
    /// What the person looks for among the tabs, or nothing.
    var query = ""
    let onSelectTab: (UUID) -> Void
    let onCloseTab: (UUID) -> Void
    let onNewTab: () -> Void
    var onSplitWithTab: ((UUID) -> Void)? = nil
    var onAskAboutPage: ((TabStateModel) -> Void)? = nil
    var onFindOnPage: ((TabStateModel) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var browser: BrowserStore { model.browser }
    private var pages: MobileBrowserPageStore { model.pages }
    private var favicons: FaviconAssets { browser.core.state.favicons }
    private var selectedTabID: UUID? { browser.shownTab?.id }
    private var savedRows: [SidebarRow] { space.sidebar.section(.saved).rows }
    private var currentRows: [SidebarRow] { space.sidebar.section(.current).rows }
    private var rowInsets: EdgeInsets {
        EdgeInsets(top: 1, leading: Self.listHorizontalInset, bottom: 1, trailing: Self.listHorizontalInset)
    }

    // MARK: - Body

    var body: some View {
        let lockedSpaceIDs = model.lockedSpaceIDs
        let hasFavorites = !pinnedTabs.isEmpty && !model.spaceAccess.isLocked(space)
        let savedEntries = Self.flattenedEntries(savedRows, in: space, depth: 0, includeCollapsedFolders: false)
        let currentEntries = Self.flattenedEntries(currentRows, in: space, depth: 0, includeCollapsedFolders: false)

        if isSidebar {
            List {
                if hasFavorites { favorites }
                ForEach(savedEntries) { entry in
                    entryRowView(entry, lockedSpaceIDs: lockedSpaceIDs)
                }
                if !savedEntries.isEmpty { sectionSeparatorRow }
                newTabRow
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(rowInsets)
                ForEach(currentEntries) { entry in
                    entryRowView(entry, lockedSpaceIDs: lockedSpaceIDs)
                }
            }
            .listStyle(.plain)
            .listSectionSpacing(0)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
        } else if !query.trimmingCharacters(in: .whitespaces).isEmpty {
            let matches = model.tabs(matching: query)
            ScrollView {
                cards(of: matches, lockedSpaceIDs: lockedSpaceIDs)
                    .padding(EdgeInsets(top: 8, leading: 16, bottom: 24, trailing: 16))
            }
            .scrollDismissesKeyboard(.interactively)
            .overlay { if matches.isEmpty { ContentUnavailableView.search(text: query) } }
        } else {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if hasFavorites {
                            favorites
                                .padding(.horizontal, Self.listHorizontalInset)
                                .padding(.vertical, 5)
                        }
                        cards(of: Self.openTabs(in: space), lockedSpaceIDs: lockedSpaceIDs)
                            .padding(EdgeInsets(top: 8, leading: 16, bottom: 24, trailing: 16))
                        if !savedEntries.isEmpty {
                            Text("Saved").font(.title3.bold())
                                .padding(.horizontal, 20)
                                .padding(.bottom, 6)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(savedEntries) { entry in
                                entryRowView(entry, lockedSpaceIDs: lockedSpaceIDs)
                                    .padding(rowInsets)
                            }
                        }
                    }
                }
                // The page shrinks into its card, so the card has to be there.
                .onAppear { if let selectedTabID { scroll.scrollTo(selectedTabID, anchor: .center) } }
            }
            .overlay {
                if !hasFavorites && savedRows.isEmpty && currentRows.isEmpty {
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

    /// The tabs that are open rather than saved or pinned, folders and splits
    /// taken apart.
    static func openTabs(in space: SpaceModel) -> [TabStateModel] {
        visibleTabs(
            from: flattenSidebarRows(space.sidebar.section(.current).rows, in: space, includeCollapsedFolders: true),
            in: space)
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

    private var favorites: some View {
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
        .listRowInsets(
            EdgeInsets(
                top: 4,
                leading: Self.listHorizontalInset,
                bottom: 6,
                trailing: Self.listHorizontalInset
            )
        )
    }

    private var sectionSeparatorRow: some View {
        Rectangle()
            .fill(Color(uiColor: .separator))
            .frame(height: 0.5)
            .padding(.horizontal, Self.rowHorizontalPadding)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(
                EdgeInsets(
                    top: 6,
                    leading: Self.listHorizontalInset,
                    bottom: 6,
                    trailing: Self.listHorizontalInset
                )
            )
    }

    /// Two pictures a row, or one larger picture for a lone tab, as Safari's
    /// tab overview shows them. It is one grid either way, so a card moves to
    /// its new place and size when the one beside it closes.
    private func cards(of tabs: [TabStateModel], lockedSpaceIDs: Set<UUID>) -> some View {
        // Cards on a phone on its side are as wide as its pages.
        let isSideways = verticalSizeClass == .compact
        let columns = [
            tabs.count == 1
                ? GridItem(.fixed(isSideways ? 420 : 268), alignment: .top)
                : GridItem(
                    .adaptive(minimum: isSideways ? 260 : 150, maximum: isSideways ? 420 : 240), spacing: 16,
                    alignment: .top)
        ]
        return LazyVGrid(columns: columns, spacing: 20) {
            ForEach(tabs) { tabCard($0, lockedSpaceIDs: lockedSpaceIDs) }
        }
        .frame(maxWidth: .infinity)
    }

    private func tabCard(_ tab: TabStateModel, lockedSpaceIDs: Set<UUID>) -> some View {
        OrbitMobileTabCard(
            tab: tab,
            title: tabTitle(tab, lockedSpaceIDs: lockedSpaceIDs),
            picture: model.tabPictures[tab.id],
            favicons: favicons,
            isShown: tab.id == selectedTabID,
            frames: cardFrames,
            select: { onSelectTab(tab.id) },
            close: tab.placement.isDurable
                ? nil : { withAnimation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) { onCloseTab(tab.id) } }
        )
        .contextMenu { tabContextMenu(for: tab) }
        .id(tab.id)
    }

    private var newTabRow: some View {
        Button(action: onNewTab) {
            HStack(spacing: Self.iconTitleSpacing) {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: Self.iconColumnWidth)

                Text("New Tab")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, Self.rowHorizontalPadding)
            .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tint(.primary)
    }

    @ViewBuilder
    private func entryRowView(_ entry: FlattenedEntry, lockedSpaceIDs: Set<UUID>) -> some View {
        if entry.row.kind.opensList, let folder = space.folders.model(entry.row.id) {
            folderRow(folder, depth: entry.depth)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(rowInsets)
        } else {
            leafRowView(entry.row, depth: entry.depth, lockedSpaceIDs: lockedSpaceIDs)
        }
    }

    private func folderRow(_ folder: FolderStateModel, depth: Int) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) {
                browser.setFolderCollapsed(folder.id, in: space.id, isCollapsed: !folder.isCollapsed)
            }
        } label: {
            HStack(spacing: Self.iconTitleSpacing) {
                Image(systemName: folder.isCollapsed ? "folder" : "folder.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: Self.iconColumnWidth)

                Text(folder.title.isEmpty ? String(localized: "Folder") : folder.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(folder.isCollapsed ? 0 : 90))
                    .frame(width: Self.trailingColumnWidth)
            }
            .padding(.leading, Self.rowHorizontalPadding + CGFloat(depth) * Self.nestingIndent)
            .padding(.trailing, Self.rowHorizontalPadding)
            .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tint(.primary)
        .accessibilityValue(folder.isCollapsed ? Text("Collapsed") : Text("Expanded"))
    }

    @ViewBuilder
    private func leafRowView(_ row: SidebarRow, depth: Int, lockedSpaceIDs: Set<UUID>) -> some View {
        if row.kind.groupsTabs {
            let members = row.members.compactMap { space.shownTab($0) }.filter(OrbitMobileTokens.isVisibleMobileTab)
            if members.count > 1 {
                inlineSplitRow(members: members, depth: depth, lockedSpaceIDs: lockedSpaceIDs)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(rowInsets)
            } else if let sole = members.first {
                tabRow(sole, depth: depth, lockedSpaceIDs: lockedSpaceIDs)
            }
        } else if let tabID = row.members.first ?? Optional(row.id),
            let tab = space.shownTab(tabID),
            OrbitMobileTokens.isVisibleMobileTab(tab)
        {
            tabRow(tab, depth: depth, lockedSpaceIDs: lockedSpaceIDs)
        }
    }

    private func inlineSplitRow(members: [TabStateModel], depth: Int, lockedSpaceIDs: Set<UUID>) -> some View {
        let isGroupActive = members.contains { $0.id == selectedTabID }
        return HStack(spacing: 0) {
            ForEach(Array(members.enumerated()), id: \.element.id) { idx, member in
                let isFocused = member.id == selectedTabID
                Button {
                    onSelectTab(member.id)
                } label: {
                    HStack(spacing: Self.iconTitleSpacing) {
                        OrbitMobileTabFavicon(
                            tab: member, favicons: favicons, size: Self.iconColumnWidth, cornerRadius: 4
                        )
                        .frame(width: Self.iconColumnWidth)
                        Text(tabTitle(member, lockedSpaceIDs: lockedSpaceIDs))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(
                        .leading,
                        idx == 0 ? Self.rowHorizontalPadding + CGFloat(depth) * Self.nestingIndent : 8
                    )
                    .padding(.trailing, idx == members.count - 1 ? Self.rowHorizontalPadding : 8)
                    .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: Self.selectedCornerRadius - 2, style: .continuous)
                            .fill(isFocused ? Color(uiColor: .secondarySystemFill) : .clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isFocused ? [.isButton, .isSelected] : .isButton)
                .contextMenu { tabContextMenu(for: member) }

                if idx < members.count - 1 {
                    Rectangle().fill(Color(uiColor: .separator)).frame(width: 0.5, height: rowHeight * 0.55)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: Self.selectedCornerRadius, style: .continuous)
                .fill(isGroupActive ? Color(uiColor: .tertiarySystemFill) : .clear)
        )
    }

    private func tabRow(_ tab: TabStateModel, depth: Int, lockedSpaceIDs: Set<UUID>) -> some View {
        let isActive = tab.id == selectedTabID
        let canClose = !tab.placement.isDurable
        let showsClose = isActive && canClose
        let title = tabTitle(tab, lockedSpaceIDs: lockedSpaceIDs)

        return HStack(spacing: 0) {
            Button {
                onSelectTab(tab.id)
            } label: {
                HStack(spacing: Self.iconTitleSpacing) {
                    OrbitMobileTabFavicon(tab: tab, favicons: favicons, size: Self.iconColumnWidth, cornerRadius: 4)
                        .frame(width: Self.iconColumnWidth)
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                }
                .padding(.leading, Self.rowHorizontalPadding + CGFloat(depth) * Self.nestingIndent)
                .padding(.trailing, showsClose ? 4 : Self.rowHorizontalPadding)
                .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)

            if showsClose {
                Button {
                    onCloseTab(tab.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: rowHeight, height: rowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Close \(title)"))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: Self.selectedCornerRadius, style: .continuous)
                .fill(isActive ? Color(uiColor: .secondarySystemFill) : .clear)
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
            .tint(Color(uiColor: .systemGray))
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
            onToggleAdBlocker: { blocking in Task { await model.toggleAdBlocker(blocking, for: tab.id) } },
            onCloseTab: { onCloseTab(tab.id) }
        )
    }

    private func tabTitle(_ tab: TabStateModel, lockedSpaceIDs: Set<UUID>) -> String {
        OrbitMobileTokens.title(for: tab, chat: model.shownChat)
    }
}
