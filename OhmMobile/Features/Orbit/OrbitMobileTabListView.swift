import SwiftUI

/// Native SwiftUI `Picker` of Spaces with Space symbol (or lock icon when locked) and checkmark.
struct OrbitSpacePicker: View {
    let model: MobileBrowserRootModel

    init(model: MobileBrowserRootModel) {
        self.model = model
    }

    private var selection: Binding<UUID> {
        Binding(
            get: { model.browser.shownSpace?.id ?? model.browser.selectedSpaceID },
            set: { id in
                guard id != (model.browser.shownSpace?.id ?? model.browser.selectedSpaceID) else { return }
                model.selectSpace(id)
            }
        )
    }

    var body: some View {
        Picker("Spaces", selection: selection) {
            ForEach(model.browser.spaceModels) { space in
                Label {
                    Text(space.settings.name)
                } icon: {
                    Image(
                        systemName: model.spaceAccess.isLocked(space)
                            ? "lock.fill"
                            : (space.settings.symbol.isEmpty ? "circle.fill" : space.settings.symbol)
                    )
                }
                .tag(space.id)
            }
        }
    }
}

/// Native Space Picker pill (`Space Name ⌄`) menu for switching isolated Spaces/profiles.
struct OrbitSpacePickerButton: View {
    let model: MobileBrowserRootModel
    var compact: Bool = false
    var onOpenSettings: (() -> Void)? = nil
    var onTogglePrivateBrowsing: (() -> Void)? = nil

    private var currentSpace: SpaceModel? { model.browser.shownSpace }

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
            HStack(spacing: compact ? 4 : 5) {
                if model.browser.isPrivateBrowsing {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                } else if let symbol = currentSpace?.settings.symbol, !symbol.isEmpty {
                    Image(systemName: symbol)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                if !compact {
                    Text(currentSpace?.settings.name ?? String(localized: "Space"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, compact ? 8 : 10)
            .frame(height: OrbitMobileTokens.ipadTabHeight)
            .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .accessibilityLabel(Text("Switch Space"))
    }
}

/// Shared context menu for mobile Orbit tabs across iPhone capsule, iPad tab pills, and Tab List rows.
/// All copied and shared URLs pass through Super Copy (`browser.core.linkToCopy(_:title:)`).
struct OrbitMobileTabMenu: View {
    let tab: TabStateModel
    let model: MobileBrowserRootModel
    var onAskAboutPage: (() -> Void)? = nil
    var onFindOnPage: (() -> Void)? = nil
    var onSplitWithTab: ((UUID) -> Void)? = nil

    static func adBlockerAction(for blockingSwitch: SiteContentBlockingSwitch) -> (title: String, systemImage: String) {
        if blockingSwitch.blocks {
            (String(localized: "Pause Ad Blocker on \(blockingSwitch.origin.host)"), "shield.slash")
        } else {
            (String(localized: "Resume Ad Blocker on \(blockingSwitch.origin.host)"), "shield.checkmark")
        }
    }

    var body: some View {
        if let space = model.browser.shownSpace {
            Self.menuItems(
                tab: tab,
                space: space,
                browser: model.browser,
                pages: model.pages,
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
                onSeparateSplit: {
                    _ = model.separateSplit(containing: tab.id)
                },
                onToggleAdBlocker: { blockingSwitch in
                    Task {
                        guard let currentSpace = model.browser.shownSpace,
                            currentSpace.id == blockingSwitch.spaceID,
                            !model.spaceAccess.isLocked(currentSpace),
                            let tabModel = currentSpace.shownTab(tab.id),
                            tabModel.surface == .webPage
                        else { return }
                        let assignment = BrowserTabRuntimeAssignment(
                            tabID: tab.id,
                            spaceID: currentSpace.id,
                            profileID: currentSpace.profileID
                        )
                        let livePage =
                            model.pages.activePage?.tabID == tab.id
                            ? model.pages.activePage
                            : model.pages.residentPage(matching: assignment)
                        let currentURL =
                            livePage != nil
                            ? livePage?.live.documentURL
                            : tabModel.url.flatMap(URL.init(string:))
                        guard let currentURL,
                            SiteOrigin(url: currentURL) == blockingSwitch.origin,
                            (try? model.browser.core.send(blockingSwitch.intent)) != nil
                        else { return }
                        await model.pages.reconcileContentBlocking()
                        model.reloadTab(tab.id)
                    }
                },
                onCloseTab: {
                    model.closeTab(tab.id)
                }
            )
        }
    }

    @ViewBuilder
    fileprivate static func menuItems(
        tab: TabStateModel,
        space: SpaceModel,
        browser: BrowserStore,
        pages: MobileBrowserPageStore,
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
        let resolvedPageURL: URL? = {
            guard tab.surface == .webPage else { return nil }
            if isShownTab, let live = pages.activePage?.live.displayURL {
                return live
            }
            return tab.url.flatMap(URL.init(string:))
        }()
        let liveDocumentURL: URL? = {
            guard tab.surface == .webPage else { return nil }
            if let page = pages.activePage, page.tabID == tab.id {
                return page.live.documentURL
            }
            let assignment = BrowserTabRuntimeAssignment(
                tabID: tab.id,
                spaceID: space.id,
                profileID: space.profileID
            )
            if let page = pages.residentPage(matching: assignment) {
                return page.live.documentURL
            }
            return tab.url.flatMap(URL.init(string:))
        }()
        let resolvedPageTitle: String? =
            isShownTab ? (pages.activePage?.live.title ?? tab.displayTitle) : tab.displayTitle
        let copiedLink: BrowserCopiedLink? = {
            guard tab.surface == .webPage, let resolvedPageURL else { return nil }
            return browser.core.linkToCopy(resolvedPageURL, title: resolvedPageTitle)
        }()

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

        if tab.surface == .webPage, !browser.isPrivateBrowsing, resolvedPageURL != nil, let onAskAboutPage {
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
            Button(action.title, systemImage: action.systemImage) {
                onToggleAdBlocker(blockingSwitch)
            }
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
            !OrbitMobileTokens.isSpaceLocked(space, in: browser.core),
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

/// 2-column grid of rounded frosted Favorites tiles shown ONLY when pinned favorites exist.
struct OrbitFavoritesGridView: View {
    let favorites: [TabStateModel]
    let selectedTabID: UUID?
    let favicons: FaviconAssets
    let onSelect: (UUID) -> Void
    let onUnpin: (UUID) -> Void

    private let columns = [
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6),
    ]

    var body: some View {
        if !favorites.isEmpty {
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(favorites) { tab in
                    let isSelected = tab.id == selectedTabID
                    Button {
                        onSelect(tab.id)
                    } label: {
                        OrbitMobileTabFavicon(
                            tab: tab,
                            favicons: favicons,
                            size: 20,
                            cornerRadius: 4
                        )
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
                        Button("Unpin Favorite", systemImage: "pin.slash") {
                            onUnpin(tab.id)
                        }
                    }
                    .accessibilityLabel(Text(tab.displayTitle))
                }
            }
        }
    }
}

/// Shared native vertical tab list used by both the iPad Left Sidebar (`.sidebar` style)
/// and the iPhone frosted Tab & Space Drawer (`.plain` style) with native swipe actions
/// and `DisclosureGroup` folders.
struct OrbitUnboxedTabListView: View {
    let browser: BrowserStore
    let pages: MobileBrowserPageStore
    let space: SpaceModel
    let rowHeight: CGFloat
    var isSidebar: Bool = false
    var tabNamespace: Namespace.ID? = nil
    let onSelectTab: (UUID) -> Void
    let onCloseTab: (UUID) -> Void
    let onNewTab: () -> Void
    var onSplitWithTab: ((UUID) -> Void)? = nil
    var onAskAboutPage: ((TabStateModel) -> Void)? = nil
    var onFindOnPage: ((TabStateModel) -> Void)? = nil
    let onToggleAdBlockerForTab: (TabStateModel, SiteContentBlockingSwitch) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

    private var favicons: FaviconAssets { browser.core.state.favicons }
    private var selectedTabID: UUID? { browser.shownTab?.id }
    private var savedRows: [SidebarRow] { space.sidebar.section(.saved).rows }
    private var currentRows: [SidebarRow] { space.sidebar.section(.current).rows }

    var body: some View {
        let list = List {
            if !savedRows.isEmpty {
                Section {
                    ForEach(savedRows) { row in
                        sidebarRowView(row, in: space)
                    }
                }
            }

            Section {
                Button(action: onNewTab) {
                    HStack(spacing: 8) {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        Text("New Tab")
                            .font(.system(size: rowHeight > 32 ? 14 : 13))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(rowInsets)

                ForEach(currentRows) { row in
                    sidebarRowView(row, in: space)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, rowHeight)

        if isSidebar {
            list.listStyle(.sidebar)
        } else {
            list.listStyle(.plain)
        }
    }

    private var rowInsets: EdgeInsets {
        EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 6)
    }

    /// Flattens a Space's visible sidebar rows in display order (saved, then current).
    static func flattenRows(in space: SpaceModel) -> [SidebarRow] {
        flattenSidebarRows(space.sidebar.section(.saved).rows, in: space, includeCollapsedFolders: true)
            + flattenSidebarRows(space.sidebar.section(.current).rows, in: space, includeCollapsedFolders: true)
    }

    /// Sidebar-order non-pinned visible tabs (saved followed by current), including tabs inside collapsed folders.
    static func orderedTabs(in space: SpaceModel) -> [TabStateModel] {
        visibleTabs(from: flattenRows(in: space), in: space)
    }

    /// Sidebar-order non-pinned visible tabs inside a folder (including nested folders).
    static func tabsInside(folder folderID: UUID, in space: SpaceModel) -> [TabStateModel] {
        visibleTabs(
            from: flattenSidebarRows(space.sidebar.inside(folderID).rows, in: space, includeCollapsedFolders: true),
            in: space
        )
    }

    static func visibleTabs(from rows: [SidebarRow], in space: SpaceModel) -> [TabStateModel] {
        rows.flatMap { row -> [TabStateModel] in
            let ids = row.members.isEmpty ? [row.id] : row.members
            return ids.compactMap { id -> TabStateModel? in
                guard let tab = space.shownTab(id),
                    OrbitMobileTokens.isVisibleMobileTab(tab),
                    tab.placement != .pinned
                else { return nil }
                return tab
            }
        }
    }

    private static func flattenSidebarRows(
        _ rows: [SidebarRow],
        in space: SpaceModel,
        includeCollapsedFolders: Bool
    ) -> [SidebarRow] {
        var result: [SidebarRow] = []
        for row in rows {
            if row.kind.opensList, let folder = space.folders.model(row.id) {
                if includeCollapsedFolders || !folder.isCollapsed {
                    result.append(
                        contentsOf: flattenSidebarRows(
                            space.sidebar.inside(folder.id).rows,
                            in: space,
                            includeCollapsedFolders: includeCollapsedFolders
                        )
                    )
                }
            } else {
                result.append(row)
            }
        }
        return result
    }

    @ViewBuilder
    private func sidebarRowView(_ row: SidebarRow, in space: SpaceModel) -> some View {
        if row.kind.opensList, let folder = space.folders.model(row.id) {
            folderDisclosure(folder, in: space)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(rowInsets)
        } else {
            leafRowView(row, in: space, depth: 0)
        }
    }

    private func folderDisclosure(_ folder: FolderStateModel, in space: SpaceModel) -> some View {
        let isExpanded = Binding(
            get: { !folder.isCollapsed },
            set: { expanded in
                withAnimation(reduceMotion ? nil : OrbitMobileTokens.drawerSpring) {
                    browser.setFolderCollapsed(folder.id, in: space.id, isCollapsed: !expanded)
                }
            }
        )
        let children = Self.flattenedEntries(
            space.sidebar.inside(folder.id).rows,
            in: space,
            depth: 0,
            includeCollapsedFolders: false
        )

        return DisclosureGroup(isExpanded: isExpanded) {
            ForEach(children) { entry in
                if entry.row.kind.opensList, let nestedFolder = space.folders.model(entry.row.id) {
                    nestedFolderHeader(nestedFolder, in: space, depth: entry.depth)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(rowInsets)
                } else {
                    leafRowView(entry.row, in: space, depth: entry.depth)
                }
            }
        } label: {
            folderLabel(folder)
        }
        .tint(.secondary)
    }

    private func nestedFolderHeader(_ folder: FolderStateModel, in space: SpaceModel, depth: Int) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : OrbitMobileTokens.drawerSpring) {
                browser.setFolderCollapsed(folder.id, in: space.id, isCollapsed: !folder.isCollapsed)
            }
        } label: {
            HStack(spacing: 7) {
                folderLabel(folder)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(folder.isCollapsed ? 0 : 90))
            }
            .padding(.leading, CGFloat(depth) * 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(folder.isCollapsed ? Text("Collapsed") : Text("Expanded"))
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

    private struct FlattenedEntry: Identifiable {
        let row: SidebarRow
        let depth: Int
        var id: UUID { row.id }
    }

    private static func flattenedEntries(
        _ rows: [SidebarRow],
        in space: SpaceModel,
        depth: Int,
        includeCollapsedFolders: Bool
    ) -> [FlattenedEntry] {
        var result: [FlattenedEntry] = []
        for row in rows {
            if row.kind.opensList, let folder = space.folders.model(row.id) {
                result.append(FlattenedEntry(row: row, depth: depth))
                if includeCollapsedFolders || !folder.isCollapsed {
                    result.append(
                        contentsOf: flattenedEntries(
                            space.sidebar.inside(folder.id).rows,
                            in: space,
                            depth: depth + 1,
                            includeCollapsedFolders: includeCollapsedFolders
                        )
                    )
                }
            } else {
                result.append(FlattenedEntry(row: row, depth: depth))
            }
        }
        return result
    }

    @ViewBuilder
    private func leafRowView(_ row: SidebarRow, in space: SpaceModel, depth: Int) -> some View {
        if row.kind.groupsTabs {
            let members = row.members.compactMap { space.shownTab($0) }.filter(OrbitMobileTokens.isVisibleMobileTab)
            if members.count > 1 {
                inlineSplitRow(members: members)
                    .padding(.leading, CGFloat(depth) * 14)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(rowInsets)
            } else if let sole = members.first {
                tabRow(sole)
                    .padding(.leading, CGFloat(depth) * 14)
            }
        } else if let tabID = row.members.first ?? Optional(row.id),
            let tab = space.shownTab(tabID),
            OrbitMobileTokens.isVisibleMobileTab(tab)
        {
            tabRow(tab)
                .padding(.leading, CGFloat(depth) * 14)
        }
    }

    /// Inline split-tab row (`[fav] A | [fav] B`) sharing one row height with a subtle inner hairline.
    private func inlineSplitRow(members: [TabStateModel]) -> some View {
        let isGroupActive = members.contains { $0.id == selectedTabID }
        return HStack(spacing: 0) {
            ForEach(Array(members.enumerated()), id: \.element.id) { idx, member in
                let isFocused = member.id == selectedTabID
                Button {
                    onSelectTab(member.id)
                } label: {
                    HStack(spacing: 6) {
                        OrbitMobileTabFavicon(
                            tab: member,
                            favicons: favicons,
                            size: 16,
                            cornerRadius: 4
                        )
                        Text(tabTitle(member))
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
                    Rectangle()
                        .fill(Color(uiColor: .separator))
                        .frame(width: 0.5, height: rowHeight * 0.55)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isGroupActive ? Color(uiColor: .tertiarySystemFill) : Color.clear)
        )
    }

    @ViewBuilder
    private func tabRow(_ tab: TabStateModel) -> some View {
        let isActive = tab.id == selectedTabID
        let canClose = !tab.placement.isDurable
        let title = tabTitle(tab)

        let rowButton = HStack(spacing: 8) {
            Button {
                onSelectTab(tab.id)
            } label: {
                HStack(spacing: 8) {
                    OrbitMobileTabFavicon(
                        tab: tab,
                        favicons: favicons,
                        size: 18,
                        cornerRadius: 4
                    )
                    Text(title)
                        .font(.system(size: rowHeight > 32 ? 14 : 13, weight: isActive ? .medium : .regular))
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
                .fill(isActive ? Color(uiColor: .tertiarySystemFill) : Color.clear)
        )
        .contextMenu { tabContextMenu(for: tab) }
        .swipeActions(edge: .trailing, allowsFullSwipe: canClose) {
            if canClose {
                Button("Close", systemImage: "xmark", role: .destructive) {
                    onCloseTab(tab.id)
                }
            }
            Button(
                tab.placement == .pinned ? "Unpin" : "Pin",
                systemImage: tab.placement == .pinned ? "pin.slash" : "pin"
            ) {
                _ = try? browser.togglePin(tab.id)
            }
            .tint(.orange)
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(rowInsets)

        if let tabNamespace {
            rowButton
                .matchedGeometryEffect(id: tab.id, in: tabNamespace)
        } else {
            rowButton
        }
    }

    private func tabContextMenu(for tab: TabStateModel) -> some View {
        let isActive = tab.id == selectedTabID
        return OrbitMobileTabMenu.menuItems(
            tab: tab,
            space: space,
            browser: browser,
            pages: pages,
            onAskAboutPage: onAskAboutPage.map { action in { action(tab) } },
            onFindOnPage: isActive ? onFindOnPage.map { action in { action(tab) } } : nil,
            onReloadOrStop: {
                if isActive {
                    pages.activePage?.reloadOrStop()
                } else {
                    onSelectTab(tab.id)
                    if pages.activePage?.tabID == tab.id {
                        pages.activePage?.reload()
                    }
                }
            },
            onSplitWithTab: onSplitWithTab.map { action in { action(tab.id) } },
            onSeparateSplit: {
                guard !OrbitMobileTokens.isSpaceLocked(space, in: browser.core),
                    !isActive || browser.allows(.separateSplitTabs),
                    browser.dissolveSplit(
                        containing: tab.id,
                        matching: BrowserSpaceRuntimeAssignment(space: space)
                    )
                else { return }
                pages.reconcile()
                pages.select()
            },
            onToggleAdBlocker: { blockingSwitch in onToggleAdBlockerForTab(tab, blockingSwitch) },
            onCloseTab: { onCloseTab(tab.id) }
        )
    }

    private func tabTitle(_ tab: TabStateModel) -> String {
        OrbitMobileTokens.title(for: tab, ohm: ohm, core: browser.core)
    }
}

/// Adds horizontal swipe-to-step-Spaces on the drawer's Space header with horizontal dominance
/// (so it never fights vertical scrolling or sheet detent drags) and rubber-band walls at both ends.
private struct OrbitSpaceHeaderSwipeModifier: ViewModifier {
    let browser: BrowserStore
    let onSelectSpace: (UUID) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var dragOffset: CGFloat = 0
    @State private var swipeHapticCount = 0

    private static let commitThreshold: CGFloat = 44
    private static let predictedCommitThreshold: CGFloat = 110

    private func adjacentSpaceID(direction: Int) -> UUID? {
        let spaces = browser.spaceModels
        guard spaces.count > 1 else { return nil }
        let currentID = browser.shownSpace?.id ?? browser.selectedSpaceID
        guard let index = spaces.firstIndex(where: { $0.id == currentID }) else { return nil }
        let targetIndex = index + direction
        guard spaces.indices.contains(targetIndex) else { return nil }
        return spaces[targetIndex].id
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
                        let dy = value.translation.height
                        guard abs(dx) > abs(dy) * 1.35, browser.spaceModels.count > 1 else { return }
                        transaction.disablesAnimations = true
                        let direction = dx < 0 ? 1 : -1
                        if adjacentSpaceID(direction: direction) != nil {
                            state = max(-36, min(36, dx * 0.4))
                        } else {
                            let damped = 12 * tanh(abs(dx) / 52)
                            state = dx < 0 ? -damped : damped
                        }
                    }
                    .onEnded { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        let pdx = value.predictedEndTranslation.width
                        guard abs(dx) > abs(dy) * 1.35,
                            abs(dx) >= Self.commitThreshold || abs(pdx) >= Self.predictedCommitThreshold
                        else { return }
                        let dominantDelta = abs(pdx) > abs(dx) ? pdx : dx
                        let direction = dominantDelta < 0 ? 1 : -1
                        guard let targetID = adjacentSpaceID(direction: direction) else { return }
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
