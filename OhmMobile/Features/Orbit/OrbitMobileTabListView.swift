import SwiftUI

/// Frosted Space Picker pill (`Space Name ⌄`) and popover for switching isolated Spaces/profiles.
struct OrbitSpacePickerButton: View {
    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    let onSelectSpace: (UUID) -> Void
    var onOpenSettings: (() -> Void)? = nil
    var onTogglePrivateBrowsing: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var isPresented = false

    private var palette: OrbitMobilePalette { OrbitMobilePalette(colorScheme: colorScheme) }
    private var currentSpace: SpaceModel? { browser.shownSpace }

    var body: some View {
        Button {
            isPresented.toggle()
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
        .buttonStyle(.plain)
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            OrbitSpacePickerPopover(
                browser: browser,
                spaceAccess: spaceAccess,
                onSelectSpace: { id in
                    isPresented = false
                    onSelectSpace(id)
                },
                onOpenSettings: onOpenSettings.map { action in
                    {
                        isPresented = false
                        action()
                    }
                },
                onTogglePrivateBrowsing: onTogglePrivateBrowsing.map { action in
                    {
                        isPresented = false
                        action()
                    }
                }
            )
            .presentationCompactAdaptation(.popover)
        }
        .accessibilityLabel(Text("Switch Space"))
    }
}

/// Frosted 240 pt popover listing isolated Spaces with 0.5 pt dividers and active checkmark.
struct OrbitSpacePickerPopover: View {
    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    let onSelectSpace: (UUID) -> Void
    var onOpenSettings: (() -> Void)? = nil
    var onTogglePrivateBrowsing: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = OrbitMobilePalette(colorScheme: colorScheme)
        let spaces = browser.spaceModels
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(spaces.enumerated()), id: \.element.id) { index, space in
                let isSelected = space.id == browser.selectedSpaceID
                let isLocked = spaceAccess.isLocked(space)
                Button {
                    onSelectSpace(space.id)
                } label: {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(OrbitAtmosphericBackdrop.spaceTintColor(for: space, isDark: palette.isDark))
                            .frame(width: 8, height: 8)
                        Text(space.settings.name)
                            .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        if isLocked {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.secondaryText)
                        } else if isSelected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if index < spaces.count - 1 {
                    Rectangle()
                        .fill(palette.hairline)
                        .frame(height: 0.5)
                        .padding(.horizontal, 12)
                }
            }

            if onTogglePrivateBrowsing != nil || onOpenSettings != nil {
                Rectangle()
                    .fill(palette.hairline)
                    .frame(height: 0.5)
                    .padding(.vertical, 4)

                if let onTogglePrivateBrowsing {
                    Button {
                        onTogglePrivateBrowsing()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: browser.isPrivateBrowsing ? "xmark.circle" : "hand.raised")
                                .font(.system(size: 12.5))
                                .foregroundStyle(palette.secondaryText)
                            Text(browser.isPrivateBrowsing ? "Exit Private Browsing" : "Private Browsing")
                                .font(.system(size: 13))
                                .foregroundStyle(palette.primaryText)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if let onOpenSettings {
                    Button {
                        onOpenSettings()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "gearshape")
                                .font(.system(size: 12.5))
                                .foregroundStyle(palette.secondaryText)
                            Text("Settings")
                                .font(.system(size: 13))
                                .foregroundStyle(palette.primaryText)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.vertical, 6)
        .frame(width: 240)
        .background(.ultraThinMaterial)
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
    let onToggleAdBlockerForTab: (TabStateModel) -> Void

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
                ForEach(flattenRows(savedRows, in: space, depth: 0)) { entry in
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

            ForEach(flattenRows(currentRows, in: space, depth: 0)) { entry in
                flattenedEntryView(entry, in: space)
            }
        }
    }

    private func flattenRows(_ rows: [SidebarRow], in space: SpaceModel, depth: Int) -> [FlattenedSidebarEntry] {
        var result: [FlattenedSidebarEntry] = []
        for row in rows {
            if row.kind.opensList, let folder = space.folders.model(row.id) {
                result.append(.folder(folder, depth: depth))
                if !folder.isCollapsed {
                    let children = space.sidebar.inside(folder.id).rows
                    result.append(contentsOf: flattenRows(children, in: space, depth: depth + 1))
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
            isRunningTask: false,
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

    @ViewBuilder
    private func tabContextMenu(for tab: TabStateModel) -> some View {
        if let blockingSwitch = siteBlockingSwitch(for: tab) {
            Button(
                blockingSwitch.blocks
                    ? "Pause Ad Blocker on \(blockingSwitch.origin.host)"
                    : "Resume Ad Blocker on \(blockingSwitch.origin.host)",
                systemImage: blockingSwitch.blocks ? "shield.slash" : "shield"
            ) {
                onToggleAdBlockerForTab(tab)
            }
        }

        if tab.surface == .webPage {
            Button("Reload", systemImage: "arrow.clockwise") {
                onSelectTab(tab.id)
                pages.activePage?.reload()
            }
        }

        Button(
            tab.placement == .pinned ? "Unpin Favorite" : "Pin to Favorites",
            systemImage: tab.placement == .pinned ? "pin.slash" : "pin"
        ) {
            _ = try? browser.togglePin(tab.id)
        }

        if supportsSplit,
            let currentSpace = browser.shownSpace,
            browser.canSplitTabWithSelectedTab(tab.id, matching: BrowserSpaceRuntimeAssignment(space: currentSpace))
        {
            Button("Split with Current Tab", systemImage: "rectangle.split.2x1") {
                onSplitWithTab(tab.id)
            }
        }

        if tab.surface == .webPage {
            Button("Duplicate Tab", systemImage: "plus.square.on.square") {
                _ = browser.duplicateTab(tab.id, in: space.id)
                pages.select()
            }
        }

        if !tab.placement.isDurable {
            Divider()
            Button("Close Tab", systemImage: "xmark", role: .destructive) {
                onCloseTab(tab.id)
            }
        }
    }

    private func siteBlockingSwitch(for tab: TabStateModel) -> SiteContentBlockingSwitch? {
        let url = tab.url.flatMap(URL.init(string:))
        return SiteContentBlockingSwitch(core: browser.core, spaceID: space.id, url: url)
    }

    private func tabTitle(_ tab: TabStateModel) -> String {
        if tab.nativeView == .ask {
            return ohm?.intelligence?.ask.selectedThread?.title ?? String(localized: "Ask")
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
    let isRunningTask: Bool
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

    private static let closeThreshold: CGFloat = -68

    private func clampedLeftDrag(_ value: DragGesture.Value) -> CGFloat? {
        guard canClose,
            value.translation.width < 0,
            abs(value.translation.width) > abs(value.translation.height) * 1.5
        else { return nil }
        return max(-84, value.translation.width)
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
                    cornerRadius: 4,
                    isRunningTask: isRunningTask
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
                        guard let clamped = clampedLeftDrag(value) else { return }
                        transaction.disablesAnimations = true
                        state = clamped
                    }
                    .onChanged { value in
                        guard let clamped = clampedLeftDrag(value) else { return }
                        didCrossCloseThreshold = clamped <= Self.closeThreshold
                    }
                    .onEnded { value in
                        defer { didCrossCloseThreshold = false }
                        guard let clamped = clampedLeftDrag(value), canClose, closingOffset == 0,
                            clamped <= Self.closeThreshold
                        else {
                            return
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
            .sensoryFeedback(.impact(weight: .light), trigger: didCrossCloseThreshold) { _, crossed in
                crossed
            }
        }
        .animation(reduceMotion ? nil : OrbitMobileTokens.drawerSpring, value: dragOffset)
        .onChange(of: dragOffset) { _, offset in
            if offset == 0 { didCrossCloseThreshold = false }
        }
    }
}
