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
    let privateBrowsing: MobilePrivateBrowsingSwitch
    /// Whether it is in the iPad's toolbar, which its menu customizes.
    var isInToolbar = false
    /// Whether it is an item of another menu, where it is named for what it holds.
    var isInMenu = false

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
                    isPrivate: model.browser.isPrivateBrowsing, toggle: privateBrowsing.toggle)
                Button("Settings", systemImage: "gearshape") { model.openSettings() }
                    .disabled(model.selectedSpaceIsLocked)
                if isInToolbar { OrbitIPadCustomizeToolbarButton(model: model) }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Label(
                isInMenu ? String(localized: "Spaces") : currentSpace?.settings.name ?? String(localized: "Space"),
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

/// The pages behind the shown one, or those after it, as a menu's items.
struct OrbitMobileHistoryItems: View {
    let model: MobileBrowserRootModel
    let page: MobileBrowserPage
    let isForward: Bool

    private var items: [BrowserNavigationHistoryItem] { isForward ? page.forwardHistory : page.backHistory }

    var body: some View {
        ForEach(items) { item in
            Button {
                guard model.selectedPage === page, items.contains(item) else { return }
                page.goToHistory(item)
            } label: {
                Label(item.title, systemImage: "globe")
            }
        }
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
struct OrbitMobileDeviceTabCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.subheadline)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
    }
}

/// Rounded Favorites tile grid shown only when pinned favorites exist.
struct OrbitFavoritesGridView: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let onSelect: (UUID) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 4)
    private var favorites: [TabStateModel] {
        model.browser.shownSpace?.shownPins.filter(OrbitMobileTokens.isVisibleMobileTab) ?? []
    }

    // MARK: - Body

    var body: some View {
        if !favorites.isEmpty {
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(favorites) { tab in
                    let isSelected = tab.id == model.browser.shownTab?.id
                    Button {
                        onSelect(tab.id)
                    } label: {
                        OrbitMobileTabFavicon(
                            tab: tab, favicons: model.browser.core.state.favicons, size: 20, cornerRadius: 4
                        )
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
                        Button("Unpin Favorite", systemImage: "star.slash") { _ = try? model.browser.togglePin(tab.id) }
                            .labelStyle(.titleAndIcon)
                    }
                    .accessibilityLabel(Text(tab.displayTitle))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }
}

/// A Space's tabs as a native list, in the iPad sidebar.
struct OrbitUnboxedTabListView: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let space: SpaceModel

    // MARK: - Body

    var body: some View {
        let savedEntries = Self.savedEntries(in: space)
        List {
            if !space.shownPins.isEmpty, !model.spaceAccess.isLocked(space) {
                OrbitFavoritesGridView(model: model, onSelect: model.selectTab)
                    .modifier(OrbitMobileBareRow(top: 4, bottom: 6))
            }
            ForEach(savedEntries, content: row)
            if !savedEntries.isEmpty { sectionSeparatorRow }
            newTabRow.modifier(OrbitMobileBareRow())
            ForEach(Self.openEntries(in: space), content: row)
        }
        .listStyle(.plain)
        .listSectionSpacing(0)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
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

    /// The rows of the saved tabs and of the folders open among them.
    static func savedEntries(in space: SpaceModel) -> [OrbitMobileTabListRow.Entry] {
        flattenedEntries(space.sidebar.section(.saved).rows, in: space, depth: 0, includeCollapsedFolders: false)
    }

    private static func openEntries(in space: SpaceModel) -> [OrbitMobileTabListRow.Entry] {
        flattenedEntries(space.sidebar.section(.current).rows, in: space, depth: 0, includeCollapsedFolders: false)
    }

    private static func flattenedEntries(
        _ rows: [SidebarRow], in space: SpaceModel, depth: Int, includeCollapsedFolders: Bool
    ) -> [OrbitMobileTabListRow.Entry] {
        rows.flatMap { row -> [OrbitMobileTabListRow.Entry] in
            var result = [OrbitMobileTabListRow.Entry(row: row, depth: depth)]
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

    private func row(_ entry: OrbitMobileTabListRow.Entry) -> some View {
        OrbitMobileTabListRow(entry: entry, model: model, space: space, onSelectTab: model.selectTab)
            .modifier(OrbitMobileBareRow())
    }

    private var sectionSeparatorRow: some View {
        Rectangle()
            .fill(Color(uiColor: .separator))
            .frame(height: 0.5)
            .padding(.horizontal, OrbitMobileTabListRow.horizontalPadding)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .modifier(OrbitMobileBareRow(top: 6, bottom: 6))
    }

    private var newTabRow: some View {
        Button(action: model.openNewTabAndSearch) {
            HStack(spacing: OrbitMobileTabListRow.iconTitleSpacing) {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: OrbitMobileTabListRow.iconColumnWidth)

                Text("New Tab")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, OrbitMobileTabListRow.horizontalPadding)
            .frame(maxWidth: .infinity, minHeight: OrbitMobileTabListRow.height, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tint(.primary)
    }

}

/// A saved or open tab, a split or a folder as a row, in the iPad sidebar and
/// under the cards of the tab overview.
struct OrbitMobileTabListRow: View {
    // MARK: - Types

    struct Entry: Identifiable, Equatable {
        let row: SidebarRow
        let depth: Int
        var id: UUID { row.id }
    }

    // MARK: - Static Variables

    fileprivate static let horizontalPadding: CGFloat = 10
    fileprivate static let iconColumnWidth: CGFloat = 18
    fileprivate static let iconTitleSpacing: CGFloat = 10
    fileprivate static let height: CGFloat = 44
    private static let trailingColumnWidth: CGFloat = 18
    private static let nestingIndent: CGFloat = 14
    private static let selectedCornerRadius: CGFloat = 8

    // MARK: - Variables

    let entry: Entry
    let model: MobileBrowserRootModel
    let space: SpaceModel
    let onSelectTab: (UUID) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var browser: BrowserStore { model.browser }
    private var favicons: FaviconAssets { browser.core.state.favicons }
    private var selectedTabID: UUID? { browser.shownTab?.id }

    // MARK: - Body

    var body: some View {
        if entry.row.kind.opensList, let folder = space.folders.model(entry.row.id) {
            folderRow(folder, depth: entry.depth)
        } else {
            leafRowView(entry.row, depth: entry.depth)
        }
    }

    // MARK: - Actions - Rows

    private func folderRow(_ folder: FolderStateModel, depth: Int) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) {
                _ = browser.setFolderCollapsed(folder.id, in: space.id, isCollapsed: !folder.isCollapsed)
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
            .padding(.leading, Self.horizontalPadding + CGFloat(depth) * Self.nestingIndent)
            .padding(.trailing, Self.horizontalPadding)
            .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .leading)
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
                inlineSplitRow(members: members, depth: depth)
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
                        idx == 0 ? Self.horizontalPadding + CGFloat(depth) * Self.nestingIndent : 8
                    )
                    .padding(.trailing, idx == members.count - 1 ? Self.horizontalPadding : 8)
                    .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .leading)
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
                    Rectangle().fill(Color(uiColor: .separator)).frame(width: 0.5, height: Self.height * 0.55)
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
                .padding(.leading, Self.horizontalPadding + CGFloat(depth) * Self.nestingIndent)
                .padding(.trailing, showsClose ? 4 : Self.horizontalPadding)
                .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .leading)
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
                        .frame(width: Self.height, height: Self.height)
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
    }

    private func tabContextMenu(for tab: TabStateModel) -> some View {
        Group { OrbitMobileTabMenu(tab: tab, model: model, isInList: true, offersSplit: model.isWide) }
            .labelStyle(.titleAndIcon)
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
