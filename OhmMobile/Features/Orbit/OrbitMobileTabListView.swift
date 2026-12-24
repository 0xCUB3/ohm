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
    let onTogglePrivateBrowsing: () -> Void
    var onCustomizeToolbar: (() -> Void)? = nil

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

            Section {
                OrbitMobilePrivateBrowsingButton(
                    isPrivate: model.browser.isPrivateBrowsing, toggle: onTogglePrivateBrowsing)
                Button("Settings", systemImage: "gearshape") { model.openSettings() }
                    .disabled(model.selectedSpaceIsLocked)
                if let onCustomizeToolbar {
                    Button("Customize Toolbar…", systemImage: "slider.horizontal.3", action: onCustomizeToolbar)
                }
            }
            .labelStyle(.titleAndIcon)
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

/// Shared context menu for tabs across iPhone, iPad, and Tab Overview.
/// All copied and shared URLs pass through Super Copy (`browser.core.linkToCopy(_:title:)`).
struct OrbitMobileTabMenu: View {
    // MARK: - Variables

    let tab: TabStateModel
    let model: MobileBrowserRootModel
    /// Whether the menu is on a tab in a list, whose Ad Blocker item only
    /// switches blocking for its site, whether the tab is the shown one or not.
    var isInList = false
    /// Whether the window has room for the tab beside the shown one.
    var offersSplit = false
    /// Asks about the page some other way than by showing its tab first.
    var onAskAboutPage: (() -> Void)? = nil

    private var browser: BrowserStore { model.browser }

    /// The tab's page, when the window shows it.
    private var page: MobileBrowserPage? { tab.id == browser.shownTab?.id ? model.pages.activePage : nil }

    private var savedURL: URL? { tab.url.flatMap(URL.init(string:)) }

    /// The document whose site the Ad Blocker item is about.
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
                        Label {
                            Text(page.readerModeState.actionTitle)
                        } icon: {
                            Image(systemName: "text.page")
                        }
                    }
                }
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
                    tab.placement == .pinned ? "Unpin Favorite" : "Pin to Favorites",
                    systemImage: tab.placement == .pinned ? "star.slash" : "star"
                ) {
                    _ = try? browser.togglePin(tab.id)
                }
            }
            if tab.surface == .webPage { Section { pageItems(in: space) } }
            Section { tabItems(in: space) }
        }
    }

    // MARK: - Actions - Items

    @ViewBuilder
    private func pageItems(in space: SpaceModel) -> some View {
        if let page {
            if !page.readerModeState.isActive { BrowserTranslationMenuItem(translation: page.translation) }
            Button("Find on Page", systemImage: "text.page.badge.magnifyingglass") { model.findOnPage() }
            Menu("Page Zoom", systemImage: "plus.magnifyingglass") {
                Button("Zoom In", systemImage: "plus.magnifyingglass") { page.zoomIn() }
                Button("Actual Size", systemImage: "1.magnifyingglass") { page.resetZoom() }
                Button("Zoom Out", systemImage: "minus.magnifyingglass") { page.zoomOut() }
            }
        }
        if let url = documentURL(in: space),
            let blocking = SiteContentBlockingSwitch(core: browser.core, spaceID: space.id, url: url)
        {
            // The page on screen leads to all the Ad Blocker did there, and
            // any other tab only switches it for its site.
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
        if !browser.isPrivateBrowsing, page?.live.displayURL ?? savedURL != nil {
            Button("Ask about Page", systemImage: "sparkles") {
                if let onAskAboutPage { return onAskAboutPage() }
                model.selectTab(tab.id)
                model.send(.ask(attachingPage: true))
            }
        }
    }

    @ViewBuilder
    private func tabItems(in space: SpaceModel) -> some View {
        let isShown = tab.id == browser.shownTab?.id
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
        if !tab.placement.isDurable {
            Button("Close Tab", systemImage: "xmark", role: .destructive) { model.closeTab(tab.id) }
        }
    }
}

/// A row of another device's tabs in the tab overview, as tall as a saved tab's.
private struct OrbitMobileDeviceTabCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.subheadline)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
    }
}

/// Keeps the shown tab's card in view while the cards are out of sight, for the page to go to. It alone reads what the
/// window shows, so the cards aren't made again each time they come up.
private struct OrbitMobileShownCardInView: ViewModifier {
    let model: MobileBrowserRootModel
    let scroll: ScrollViewProxy

    func body(content: Content) -> some View {
        let isShown = model.presentation.surface == .overview
        content
            .onAppear { model.browser.shownTab.map { scroll.scrollTo($0.id) } }
            // Laying out other cards takes more than a frame, so it waits until the page is out of its own.
            .task(id: isShown ? nil : model.browser.shownTab?.id) {
                guard !isShown, let id = model.browser.shownTab?.id,
                    (try? await Task.sleep(for: OrbitMobileTokens.landing)) != nil
                else { return }
                scroll.scrollTo(id)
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

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 4)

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

    private static let rowHorizontalPadding: CGFloat = 10
    private static let iconColumnWidth: CGFloat = 18
    private static let iconTitleSpacing: CGFloat = 10
    private static let trailingColumnWidth: CGFloat = 18
    private static let nestingIndent: CGFloat = 14
    private static let selectedCornerRadius: CGFloat = 8
    private static let rowHeight: CGFloat = 44

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let space: SpaceModel
    var isSidebar: Bool = false
    /// Told where the cards are, for the page to shrink into its own.
    var cardFrames: OrbitMobileCardFrames? = nil
    /// What the person looks for among the tabs, or nothing.
    var query = ""
    let onSelectTab: (UUID) -> Void

    @Environment(BrowserSync.self) private var sync: BrowserSync?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// The card the finger picked up to move.
    @State private var heldID: UUID?

    private var browser: BrowserStore { model.browser }
    private var pages: MobileBrowserPageStore { model.pages }
    private var favicons: FaviconAssets { browser.core.state.favicons }
    private var selectedTabID: UUID? { browser.shownTab?.id }
    private var pinnedTabs: [TabStateModel] { space.shownPins.filter(OrbitMobileTokens.isVisibleMobileTab) }
    private var savedRows: [SidebarRow] { space.sidebar.section(.saved).rows }
    private var currentRows: [SidebarRow] { space.sidebar.section(.current).rows }

    // MARK: - Body

    var body: some View {
        let hasFavorites = !pinnedTabs.isEmpty && !model.spaceAccess.isLocked(space)
        let savedEntries = Self.flattenedEntries(savedRows, in: space, depth: 0, includeCollapsedFolders: false)
        let currentEntries = Self.flattenedEntries(currentRows, in: space, depth: 0, includeCollapsedFolders: false)

        if isSidebar {
            List {
                if hasFavorites { favorites }
                ForEach(savedEntries) { entry in
                    entryRowView(entry)
                }
                if !savedEntries.isEmpty { sectionSeparatorRow }
                newTabRow.modifier(OrbitMobileBareRow())
                ForEach(currentEntries) { entry in
                    entryRowView(entry)
                }
            }
            .listStyle(.plain)
            .listSectionSpacing(0)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
        } else if !query.trimmingCharacters(in: .whitespaces).isEmpty {
            let matches = model.tabs(matching: query)
            ScrollView {
                cards(of: matches)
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
                                .padding(.horizontal, OrbitMobileBareRow.horizontalInset)
                                .padding(.vertical, 5)
                        }
                        cards(of: Self.openTabs(in: space))
                            .padding(EdgeInsets(top: 8, leading: 16, bottom: 24, trailing: 16))
                        if !savedEntries.isEmpty {
                            Text("Saved").font(.title3.bold())
                                .padding(.horizontal, 20)
                                .padding(.bottom, 6)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(savedEntries) { entry in
                                entryRowView(entry)
                                    .padding(.horizontal, OrbitMobileBareRow.horizontalInset)
                                    .padding(.vertical, 1)
                            }
                        }
                        if let sync, !browser.isPrivateBrowsing {
                            ForEach(sync.devices(in: space.id), id: \.device.id) { deviceTabs($0, sync: sync) }
                        }
                    }
                    .padding(.bottom, 24)
                }
                // As in Safari, a tap beside the cards goes back to the page.
                .contentShape(.rect)
                .onTapGesture { model.send(.close) }
                // The page shrinks into its card, so the card has to be there.
                .modifier(OrbitMobileShownCardInView(model: model, scroll: scroll))
            }
            .overlay {
                if !hasFavorites && savedRows.isEmpty && currentRows.isEmpty {
                    ContentUnavailableView("No Open Tabs", systemImage: "square.on.square")
                }
            }
        }
    }

    // MARK: - Row Ordering Helpers

    static func orderedTabs(in space: SpaceModel) -> [TabStateModel] {
        allTabs(space.sidebar.section(.saved).rows, in: space) + openTabs(in: space)
    }

    /// The tabs that are open rather than saved or pinned, folders and splits
    /// taken apart.
    static func openTabs(in space: SpaceModel) -> [TabStateModel] {
        allTabs(space.sidebar.section(.current).rows, in: space)
    }

    static func tabsInside(folder folderID: UUID, in space: SpaceModel) -> [TabStateModel] {
        allTabs(space.sidebar.inside(folderID).rows, in: space)
    }

    /// The tabs of `rows` and of every folder in them, open or not.
    private static func allTabs(_ rows: [SidebarRow], in space: SpaceModel) -> [TabStateModel] {
        visibleTabs(
            from: flattenedEntries(rows, in: space, depth: 0, includeCollapsedFolders: true)
                .filter { !($0.row.kind.opensList && space.folders.model($0.row.id) != nil) }.map(\.row),
            in: space)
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
            onUnpin: { id in _ = try? browser.togglePin(id) }
        )
        .modifier(OrbitMobileBareRow(top: 4, bottom: 6))
    }

    /// The tabs open on another device, below this one's own.
    private func deviceTabs(_ device: DeviceTabs, sync: BrowserSync) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(device.heading).font(.title3.bold())
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)
            ForEach(device.tabs, id: \.id) { tab in
                BrowserDeviceTabRow(
                    tab: tab, deviceName: device.device.name, sync: sync, card: OrbitMobileDeviceTabCard(),
                    open: { url in
                        model.open(url.absoluteString, inNewTab: true)
                        model.send(.close)
                    }
                )
                .padding(.horizontal, OrbitMobileBareRow.horizontalInset)
            }
        }
    }

    private var sectionSeparatorRow: some View {
        Rectangle()
            .fill(Color(uiColor: .separator))
            .frame(height: 0.5)
            .padding(.horizontal, Self.rowHorizontalPadding)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .modifier(OrbitMobileBareRow(top: 6, bottom: 6))
    }

    /// Two pictures a row, or one larger picture for a lone tab, as Safari's
    /// tab overview shows them. It is one grid either way, so a card moves to
    /// its new place and size when the one beside it closes.
    private func cards(of tabs: [TabStateModel]) -> some View {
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
            ForEach(tabs) { tab in
                tabCard(tab).modifier(OrbitMobileTabReorder(tab: tab, browser: browser, heldID: $heldID))
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func tabCard(_ tab: TabStateModel) -> some View {
        OrbitMobileTabCard(
            tab: tab,
            title: tabTitle(tab),
            picture: model.tabPictures[tab.id],
            favicons: favicons,
            browser: browser,
            frames: cardFrames,
            select: { onSelectTab(tab.id) },
            close: tab.placement.isDurable
                ? nil : { withAnimation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) { model.closeTab(tab.id) } }
        )
        .contextMenu { tabContextMenu(for: tab) }
        .id(tab.id)
    }

    private var newTabRow: some View {
        Button(action: model.openNewTabAndSearch) {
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
            .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tint(.primary)
    }

    @ViewBuilder
    private func entryRowView(_ entry: FlattenedEntry) -> some View {
        if entry.row.kind.opensList, let folder = space.folders.model(entry.row.id) {
            folderRow(folder, depth: entry.depth).modifier(OrbitMobileBareRow())
        } else {
            leafRowView(entry.row, depth: entry.depth)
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
            .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tint(.primary)
        .accessibilityValue(folder.isCollapsed ? Text("Collapsed") : Text("Expanded"))
    }

    @ViewBuilder
    private func leafRowView(_ row: SidebarRow, depth: Int) -> some View {
        if row.kind.groupsTabs {
            let members = row.members.compactMap { space.shownTab($0) }.filter(OrbitMobileTokens.isVisibleMobileTab)
            if members.count > 1 {
                inlineSplitRow(members: members, depth: depth).modifier(OrbitMobileBareRow())
            } else if let sole = members.first {
                tabRow(sole, depth: depth)
            }
        } else if let tabID = row.members.first ?? Optional(row.id),
            let tab = space.shownTab(tabID),
            OrbitMobileTokens.isVisibleMobileTab(tab)
        {
            tabRow(tab, depth: depth)
        }
    }

    private func inlineSplitRow(members: [TabStateModel], depth: Int) -> some View {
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
                        Text(tabTitle(member))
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
                    .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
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
                    Rectangle().fill(Color(uiColor: .separator)).frame(width: 0.5, height: Self.rowHeight * 0.55)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: Self.selectedCornerRadius, style: .continuous)
                .fill(isGroupActive ? Color(uiColor: .tertiarySystemFill) : .clear)
        )
    }

    private func tabRow(_ tab: TabStateModel, depth: Int) -> some View {
        let isActive = tab.id == selectedTabID
        let canClose = !tab.placement.isDurable
        let showsClose = isActive && canClose
        let title = tabTitle(tab)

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
                .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)

            if showsClose {
                Button {
                    model.closeTab(tab.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: Self.rowHeight, height: Self.rowHeight)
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
                Button("Close", systemImage: "xmark", role: .destructive) { model.closeTab(tab.id) }
            }
            Button(
                tab.placement == .pinned ? "Unpin" : "Pin",
                systemImage: tab.placement == .pinned ? "pin.slash" : "pin"
            ) {
                _ = try? browser.togglePin(tab.id)
            }
            .tint(Color(uiColor: .systemGray))
        }
        .modifier(OrbitMobileBareRow())
    }

    private func tabContextMenu(for tab: TabStateModel) -> some View {
        OrbitMobileTabMenu(tab: tab, model: model, isInList: true, offersSplit: isSidebar)
    }

    private func tabTitle(_ tab: TabStateModel) -> String {
        OrbitMobileTokens.title(for: tab, chat: model.shownChat)
    }
}

/// A row that is all its own content, with none of the list's look.
private struct OrbitMobileBareRow: ViewModifier {
    static let horizontalInset: CGFloat = 12

    var top: CGFloat = 1
    var bottom: CGFloat = 1

    func body(content: Content) -> some View {
        content
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(
                EdgeInsets(top: top, leading: Self.horizontalInset, bottom: bottom, trailing: Self.horizontalInset))
    }
}
