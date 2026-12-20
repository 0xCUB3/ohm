import SwiftUI

/// Native Space Picker pill (`Space Name ⌄`) menu for switching isolated Spaces/profiles.
struct OrbitSpacePickerButton: View {
    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    let onSelectSpace: (UUID) -> Void
    var onOpenSettings: (() -> Void)? = nil
    var onTogglePrivateBrowsing: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    private var palette: OrbitMobilePalette { OrbitMobilePalette(colorScheme: colorScheme) }
    private var currentSpace: SpaceModel? { browser.shownSpace }

    private var spaceSelection: Binding<UUID> {
        Binding(
            get: { browser.shownSpace?.id ?? browser.selectedSpaceID },
            set: { id in
                guard id != (browser.shownSpace?.id ?? browser.selectedSpaceID) else { return }
                onSelectSpace(id)
            }
        )
    }

    var body: some View {
        Menu {
            Picker("Spaces", selection: spaceSelection) {
                ForEach(browser.spaceModels) { space in
                    Label {
                        Text(space.settings.name)
                    } icon: {
                        Image(
                            systemName: spaceAccess.isLocked(space)
                                ? "lock.fill"
                                : (space.settings.symbol.isEmpty ? "circle.fill" : space.settings.symbol)
                        )
                    }
                    .tag(space.id)
                }
            }

            if onTogglePrivateBrowsing != nil || onOpenSettings != nil {
                Section {
                    if let onTogglePrivateBrowsing {
                        Button(
                            browser.isPrivateBrowsing ? "Exit Private Browsing" : "Private Browsing",
                            systemImage: browser.isPrivateBrowsing ? "xmark.circle" : "hand.raised",
                            action: onTogglePrivateBrowsing
                        )
                    }
                    if let onOpenSettings {
                        Button("Settings", systemImage: "gearshape", action: onOpenSettings)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                if browser.isPrivateBrowsing {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)
                } else if let symbol = currentSpace?.settings.symbol, !symbol.isEmpty {
                    Image(systemName: symbol)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                }
                Text(currentSpace?.settings.name ?? String(localized: "Space"))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
            }
            .padding(.horizontal, 10)
            .frame(height: OrbitMobileTokens.ipadTabHeight)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(palette.spacePickerFill)
            )
        }
        .accessibilityLabel(Text("Switch Space"))
    }
}

/// Shared context menu for mobile Orbit tabs across iPhone capsule, iPad tab pills, and Tab List rows.
/// All copied and shared URLs pass through Super Copy (`browser.core.linkToCopy(_:title:)`).
struct OrbitMobileTabMenu: View {
    let tab: TabStateModel
    let space: SpaceModel
    let browser: BrowserStore
    let pages: MobileBrowserPageStore
    var pageURL: URL? = nil
    var pageTitle: String? = nil
    var isLoading: Bool = false
    var onAskAboutPage: (() -> Void)? = nil
    var onFindOnPage: (() -> Void)? = nil
    var onReloadOrStop: (() -> Void)? = nil
    var onSplitWithTab: (() -> Void)? = nil
    let onToggleAdBlocker: (SiteContentBlockingSwitch) -> Void
    var onCloseTab: (() -> Void)? = nil

    private var resolvedPageURL: URL? {
        guard tab.surface == .webPage else { return nil }
        if let pageURL { return pageURL }
        if tab.id == browser.shownTab?.id, let live = pages.activePage?.live.displayURL {
            return live
        }
        return tab.url.flatMap(URL.init(string:))
    }

    private var liveDocumentURL: URL? {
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
    }

    private var resolvedPageTitle: String? {
        if let pageTitle { return pageTitle }
        if tab.id == browser.shownTab?.id, let live = pages.activePage?.live.title {
            return live
        }
        return tab.displayTitle
    }

    private var copiedLink: BrowserCopiedLink? {
        guard tab.surface == .webPage, let resolvedPageURL else { return nil }
        return browser.core.linkToCopy(resolvedPageURL, title: resolvedPageTitle)
    }

    static func adBlockerAction(for blockingSwitch: SiteContentBlockingSwitch) -> (title: String, systemImage: String) {
        if blockingSwitch.blocks {
            (String(localized: "Pause Ad Blocker on \(blockingSwitch.origin.host)"), "shield.slash")
        } else {
            (String(localized: "Resume Ad Blocker on \(blockingSwitch.origin.host)"), "shield.checkmark")
        }
    }

    var body: some View {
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
            let action = Self.adBlockerAction(for: blockingSwitch)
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
            tab.id != browser.shownTab?.id || browser.allows(.separateSplitTabs)
        {
            Button("Separate Tabs", systemImage: "rectangle.split.2x1.slash") {
                guard !OrbitMobileTokens.isSpaceLocked(space, in: browser.core),
                    tab.id != browser.shownTab?.id || browser.allows(.separateSplitTabs),
                    browser.dissolveSplit(
                        containing: tab.id,
                        matching: BrowserSpaceRuntimeAssignment(space: space)
                    )
                else { return }
                pages.reconcile()
                pages.select()
            }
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

    @Environment(\.colorScheme) private var colorScheme

    private let columns = [
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6),
    ]

    var body: some View {
        let palette = OrbitMobilePalette(colorScheme: colorScheme)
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
                            fill: isSelected ? palette.activeTabFill : palette.subtleControlFill,
                            activeRim: isSelected ? palette.specularRim : nil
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

/// Shared unboxed Orbit vertical tab list used by both the iPad Left Sidebar (30 pt rows)
/// and the iPhone frosted Tab & Space Drawer (36 pt rows).
struct OrbitUnboxedTabListView: View {
    let browser: BrowserStore
    let pages: MobileBrowserPageStore
    let space: SpaceModel
    let rowHeight: CGFloat
    let supportsSplit: Bool
    var tabNamespace: Namespace.ID? = nil
    let onSelectTab: (UUID) -> Void
    let onCloseTab: (UUID) -> Void
    let onNewTab: () -> Void
    let onSplitWithTab: (UUID) -> Void
    var onAskAboutPage: ((TabStateModel) -> Void)? = nil
    var onFindOnPage: ((TabStateModel) -> Void)? = nil
    let onToggleAdBlockerForTab: (TabStateModel, SiteContentBlockingSwitch) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

    private var palette: OrbitMobilePalette { OrbitMobilePalette(colorScheme: colorScheme) }
    private var favicons: FaviconAssets { browser.core.state.favicons }
    private var selectedTabID: UUID? { browser.shownTab?.id }

    private var savedRows: [SidebarRow] { space.sidebar.section(.saved).rows }
    private var currentRows: [SidebarRow] { space.sidebar.section(.current).rows }

    private enum FlattenedSidebarEntry: Identifiable {
        case folder(FolderStateModel, depth: Int)
        case split(id: UUID, members: [TabStateModel], depth: Int)
        case tab(TabStateModel, depth: Int)

        var id: UUID {
            switch self {
            case .folder(let folder, _): folder.id
            case .split(let id, _, _): id
            case .tab(let tab, _): tab.id
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !savedRows.isEmpty {
                ForEach(Self.flattenRows(savedRows, in: space, depth: 0)) { entry in
                    flattenedEntryView(entry, in: space)
                }

                Rectangle()
                    .fill(palette.hairline)
                    .frame(height: 0.5)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 4)
            }

            // Quiet "+ New Tab" row (transparent at rest, zero border).
            Button(action: onNewTab) {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 18)
                    Text("New Tab")
                        .font(.system(size: rowHeight > 32 ? 14 : 13))
                        .foregroundStyle(palette.secondaryText)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(height: rowHeight)
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)

            ForEach(Self.flattenRows(currentRows, in: space, depth: 0)) { entry in
                flattenedEntryView(entry, in: space)
            }
        }
    }

    /// Sidebar-order non-pinned visible tabs (saved followed by current), including tabs inside collapsed folders.
    static func orderedTabs(in space: SpaceModel) -> [TabStateModel] {
        let entries =
            flattenRows(space.sidebar.section(.saved).rows, in: space, depth: 0, includeCollapsedFolders: true)
            + flattenRows(space.sidebar.section(.current).rows, in: space, depth: 0, includeCollapsedFolders: true)
        return entries.flatMap { entry -> [TabStateModel] in
            switch entry {
            case .folder: []
            case .split(_, let members, _): members.filter { $0.placement != .pinned }
            case .tab(let tab, _): tab.placement == .pinned ? [] : [tab]
            }
        }
    }

    private static func flattenRows(
        _ rows: [SidebarRow],
        in space: SpaceModel,
        depth: Int,
        includeCollapsedFolders: Bool = false
    ) -> [FlattenedSidebarEntry] {
        var result: [FlattenedSidebarEntry] = []
        for row in rows {
            if row.kind.opensList, let folder = space.folders.model(row.id) {
                result.append(.folder(folder, depth: depth))
                if includeCollapsedFolders || !folder.isCollapsed {
                    let children = space.sidebar.inside(folder.id).rows
                    result.append(
                        contentsOf: flattenRows(
                            children,
                            in: space,
                            depth: depth + 1,
                            includeCollapsedFolders: includeCollapsedFolders
                        )
                    )
                }
            } else if row.kind.groupsTabs {
                let members = row.members.compactMap { space.shownTab($0) }.filter(OrbitMobileTokens.isVisibleMobileTab)
                if members.count > 1 {
                    result.append(.split(id: row.id, members: members, depth: depth))
                } else if let sole = members.first {
                    result.append(.tab(sole, depth: depth))
                }
            } else if let tabID = row.members.first ?? Optional(row.id),
                let tab = space.shownTab(tabID),
                OrbitMobileTokens.isVisibleMobileTab(tab)
            {
                result.append(.tab(tab, depth: depth))
            }
        }
        return result
    }

    @ViewBuilder
    private func flattenedEntryView(_ entry: FlattenedSidebarEntry, in space: SpaceModel) -> some View {
        switch entry {
        case .folder(let folder, let depth):
            folderHeaderRow(folder: folder, space: space, depth: depth)
        case .split(_, let members, let depth):
            inlineSplitRow(members: members, depth: depth)
        case .tab(let tab, let depth):
            tabRow(tab, depth: depth)
        }
    }

    private func folderHeaderRow(folder: FolderStateModel, space: SpaceModel, depth: Int) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0)) {
                browser.setFolderCollapsed(folder.id, in: space.id, isCollapsed: !folder.isCollapsed)
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: folder.isCollapsed ? "folder" : "folder.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: 18)
                Text(folder.title.isEmpty ? String(localized: "Folder") : folder.title)
                    .font(.system(size: rowHeight > 32 ? 14 : 13, weight: .medium))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
                    .rotationEffect(.degrees(folder.isCollapsed ? 0 : 90))
            }
            .padding(.leading, 8 + CGFloat(depth) * 14)
            .padding(.trailing, 8)
            .frame(height: rowHeight)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    /// Inline split-tab row (`[fav] A | [fav] B`) sharing one row height with a subtle 0.5 pt inner hairline.
    private func inlineSplitRow(members: [TabStateModel], depth: Int) -> some View {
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
                            .foregroundStyle(isFocused ? palette.primaryText : palette.secondaryText)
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
                        .fill(palette.hairline)
                        .frame(width: 0.5, height: rowHeight * 0.55)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isGroupActive ? palette.activeTabFill : Color.clear)
        )
        .padding(.leading, CGFloat(depth) * 14)
    }

    @ViewBuilder
    private func tabRow(_ tab: TabStateModel, depth: Int) -> some View {
        let isActive = tab.id == selectedTabID
        let rowContent = OrbitSwipeableTabRow(
            tab: tab,
            title: tabTitle(tab),
            favicons: favicons,
            isActive: isActive,
            rowHeight: rowHeight,
            indent: CGFloat(depth) * 14,
            canClose: !tab.placement.isDurable,
            onSelect: { onSelectTab(tab.id) },
            onClose: { onCloseTab(tab.id) }
        )
        .contextMenu { tabContextMenu(for: tab) }

        if let tabNamespace {
            rowContent
                .matchedGeometryEffect(id: tab.id, in: tabNamespace)
        } else {
            rowContent
        }
    }

    private func tabContextMenu(for tab: TabStateModel) -> some View {
        let isActive = tab.id == selectedTabID
        return OrbitMobileTabMenu(
            tab: tab,
            space: space,
            browser: browser,
            pages: pages,
            isLoading: isActive && pages.activePage?.live.isLoading == true,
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
            onSplitWithTab: supportsSplit ? { onSplitWithTab(tab.id) } : nil,
            onToggleAdBlocker: { blockingSwitch in onToggleAdBlockerForTab(tab, blockingSwitch) },
            onCloseTab: { onCloseTab(tab.id) }
        )
    }

    private func tabTitle(_ tab: TabStateModel) -> String {
        if tab.nativeView == .ask {
            let locked = OrbitMobileTokens.lockedSpaceIDs(in: browser.core)
            return ohm?.intelligence?.ask.visibleSelectedThread(
                isSpaceLocked: { locked.contains($0) },
                spaceIDForTab: { OrbitMobileTokens.spaceID(forTab: $0, in: browser.core) }
            )?.title ?? String(localized: "Ask")
        }
        if !tab.displayTitle.isEmpty { return tab.displayTitle }
        if let host = tab.url.flatMap(URL.init(string:))?.host(), !host.isEmpty { return host }
        return String(localized: "New Tab")
    }
}

/// Unboxed single tab row: 100% transparent idle, soft translucent fill ONLY when active,
/// `×` shown only on active row, plus smooth left-swipe-to-close on touch devices.
private struct OrbitSwipeableTabRow: View {
    let tab: TabStateModel
    let title: String
    let favicons: FaviconAssets
    let isActive: Bool
    let rowHeight: CGFloat
    let indent: CGFloat
    let canClose: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var dragOffset: CGFloat = 0
    @State private var closingOffset: CGFloat = 0
    @State private var didCrossCloseThreshold = false
    @State private var closeHapticCount = 0

    private static let closeThreshold: CGFloat = -68
    private static let predictedCloseThreshold: CGFloat = -220

    private func isHorizontalLeftDrag(_ value: DragGesture.Value) -> Bool {
        canClose
            && value.translation.width < 0
            && abs(value.translation.width) > abs(value.translation.height) * 1.5
    }

    private func rubberBandLeftDrag(_ value: DragGesture.Value) -> CGFloat? {
        guard isHorizontalLeftDrag(value) else { return nil }
        let distance = abs(value.translation.width)
        let threshold = abs(Self.closeThreshold)
        if distance <= threshold {
            return -distance
        }
        return Self.closeThreshold - 28 * tanh((distance - threshold) / 60)
    }

    var body: some View {
        let palette = OrbitMobilePalette(colorScheme: colorScheme)
        ZStack(alignment: .trailing) {
            if canClose, dragOffset + closingOffset < -18 {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.red.opacity(0.85))
                    .padding(.trailing, 12)
                    .opacity(min(1, Double(-(dragOffset + closingOffset) - 18) / 36))
            }

            HStack(spacing: 8) {
                OrbitMobileTabFavicon(
                    tab: tab,
                    favicons: favicons,
                    size: 18,
                    cornerRadius: 4
                )
                Text(title)
                    .font(.system(size: rowHeight > 32 ? 14 : 13, weight: isActive ? .medium : .regular))
                    .foregroundStyle(isActive ? palette.primaryText : palette.primaryText.opacity(0.78))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if isActive, canClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.secondaryText)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle().inset(by: -11))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Close \(title)"))
                }
            }
            .padding(.leading, 8 + indent)
            .padding(.trailing, 6)
            .frame(height: rowHeight)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isActive ? palette.activeTabFill : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .offset(x: dragOffset + closingOffset)
            .onTapGesture(perform: onSelect)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(title))
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
            .accessibilityActions {
                if canClose {
                    Button("Close Tab", action: onClose)
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 16)
                    .updating($dragOffset) { value, state, transaction in
                        guard let offset = rubberBandLeftDrag(value) else { return }
                        transaction.disablesAnimations = true
                        state = offset
                    }
                    .onChanged { value in
                        guard let offset = rubberBandLeftDrag(value) else {
                            didCrossCloseThreshold = false
                            return
                        }
                        let crossed = offset <= Self.closeThreshold
                        if crossed, !didCrossCloseThreshold {
                            closeHapticCount += 1
                        }
                        didCrossCloseThreshold = crossed
                    }
                    .onEnded { value in
                        let crossedDistance = (rubberBandLeftDrag(value) ?? 0) <= Self.closeThreshold
                        let crossedVelocity =
                            isHorizontalLeftDrag(value)
                            && value.predictedEndTranslation.width <= Self.predictedCloseThreshold
                        defer { didCrossCloseThreshold = false }
                        guard canClose, closingOffset == 0, crossedDistance || crossedVelocity else {
                            return
                        }
                        if !crossedDistance {
                            closeHapticCount += 1
                        }
                        if reduceMotion {
                            onClose()
                        } else {
                            withAnimation(OrbitMobileTokens.drawerSpring, completionCriteria: .logicallyComplete) {
                                closingOffset = -120
                            } completion: {
                                onClose()
                                closingOffset = 0
                            }
                        }
                    }
            )
            .sensoryFeedback(.impact(weight: .light), trigger: closeHapticCount)
        }
        .animation(reduceMotion ? nil : OrbitMobileTokens.drawerSpring, value: dragOffset)
        .onChange(of: dragOffset) { _, offset in
            if offset == 0 { didCrossCloseThreshold = false }
        }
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
            .animation(reduceMotion ? nil : OrbitMobileTokens.capsuleSpring, value: dragOffset)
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
