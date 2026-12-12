import SwiftUI

/// Orbit's exact `260 pt` frosted Sidebar:
/// 1. `40 pt` header (`[traffic lights spacer] [sidebar.left]` leading, `[←] [→] [↻]` trailing)
/// 2. NO permanent URL bar
/// 3. 2-column Favorites grid (`42 pt` tall, `10 pt` continuous radius) when favorites exist
/// 4. Quiet Space header + collapsible Folders (`14 pt` indent) & inline split-tab rows + `0.5 pt` hairline
/// 5. Quiet `+ New Tab` row + vertical `30 pt` tab rows (`matchedGeometryEffect` matching Topbar)
/// 6. Ultra-quiet bottom footer (tiny Space icon switcher when >1 Space, plus quiet bottom-right `+`)
struct OrbitSidebarView: View {
    let model: BrowserRootModel
    let tabsNamespace: Namespace.ID
    let isFullScreen: Bool
    let sidebarOnRight: Bool
    let onToggleSidebar: () -> Void
    let onOpenCommandPalette: () -> Void
    let agentBeads: OrbitAgentBeadsController
    var activeDrawerThreadID: UUID? = nil

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.colorScheme) private var colorScheme
    @State private var isNewTabHovered = false

    private var spaces: [SpaceModel] {
        model.browser.spaceModels.filter { !model.browser.isDeleting($0.id) }
    }

    private var activeSpace: SpaceModel? {
        model.browser.shownSpace
    }

    private var selectedTabID: UUID? {
        model.browser.shownTab?.id
    }

    private var activeSplitTabIDs: Set<UUID> {
        Set(model.browser.shownCards.map(\.id))
    }

    private var pinnedTabs: [TabStateModel] {
        activeSpace?.shownPins ?? []
    }

    private var savedRows: [SidebarRow] {
        activeSpace?.sidebar.section(.saved).rows ?? []
    }

    private var currentRows: [SidebarRow] {
        activeSpace?.sidebar.section(.current).rows ?? []
    }

    var body: some View {
        VStack(spacing: 0) {
            headerRow

            if let space = activeSpace {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 8) {
                        // 2-column Favorites Grid (only when pinned favorites exist).
                        if !pinnedTabs.isEmpty {
                            favoritesGrid(in: space)
                        }

                        // Quiet Space title row (opens Space Picker popover).
                        OrbitSpacePickerView(model: model, style: .sidebarHeader)

                        // Pinned / Saved Folders & Saved Tabs.
                        if !savedRows.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                OrbitSidebarRowList(
                                    rows: savedRows,
                                    space: space,
                                    model: model,
                                    tabsNamespace: tabsNamespace,
                                    selectedTabID: selectedTabID,
                                    activeSplitTabIDs: activeSplitTabIDs,
                                    depth: 0
                                )
                            }
                        }

                        // 0.5 pt subtle hairline divider separating Pinned/Saved from Daily Tabs.
                        if !pinnedTabs.isEmpty || !savedRows.isEmpty {
                            Rectangle()
                                .fill(OrbitTokens.hairlineDivider(for: colorScheme))
                                .frame(height: 0.5)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                        }

                        // Quiet `+ New Tab` row.
                        newTabRow

                        // Daily Tabs (`30 pt` rows sharing matchedGeometryEffect with Topbar).
                        VStack(alignment: .leading, spacing: 4) {
                            OrbitSidebarRowList(
                                rows: currentRows,
                                space: space,
                                model: model,
                                tabsNamespace: tabsNamespace,
                                selectedTabID: selectedTabID,
                                activeSplitTabIDs: activeSplitTabIDs,
                                depth: 0
                            )
                        }
                    }
                    .padding(.horizontal, OrbitTokens.bezel)
                    .padding(.top, 6)
                    .padding(.bottom, 12)
                }
                .orbitScrollEdgeFade(top: 10, bottom: 14)
            } else {
                Spacer(minLength: 0)
            }

            bottomFooter
        }
        .frame(width: OrbitTokens.sidebarWidth)
        .frame(maxHeight: .infinity)
    }

    // MARK: - 40 pt Header Row

    private var headerRow: some View {
        let activePage = model.pages.activePage
        let isLoading = activePage?.live.isLoading == true

        return ZStack {
            OrbitWindowDragArea()

            HStack(spacing: 2) {
                // Reserve traffic lights slot at leading edge of the header band.
                if !isFullScreen {
                    Color.clear
                        .frame(width: OrbitTokens.trafficLightsSpacerWidth, height: OrbitTokens.controlHeight)
                        .allowsHitTesting(false)
                }

                OrbitButton(
                    systemImage: "sidebar.left",
                    accessibilityLabel: "Switch to Topbar",
                    action: onToggleSidebar
                )

                Spacer(minLength: 4)

                OrbitButton(
                    systemImage: "arrow.left",
                    accessibilityLabel: "Back",
                    isEnabled: model.pages.canGoBack,
                    action: { model.pages.goBack() }
                )
                OrbitButton(
                    systemImage: "arrow.right",
                    accessibilityLabel: "Forward",
                    isEnabled: model.pages.canGoForward,
                    action: { model.pages.goForward() }
                )
                OrbitButton(
                    systemImage: isLoading ? "xmark" : "arrow.clockwise",
                    accessibilityLabel: isLoading ? "Stop Loading" : "Reload",
                    isEnabled: activePage != nil,
                    action: {
                        if isLoading {
                            activePage?.stopLoading()
                        } else {
                            model.pages.reloadOrStop()
                        }
                    }
                )
            }
            .padding(.horizontal, OrbitTokens.bezel)
        }
        .frame(height: OrbitTokens.topbarHeight)
    }

    // MARK: - 2-Column Favorites Grid

    private func favoritesGrid(in space: SpaceModel) -> some View {
        let columns = [
            GridItem(.flexible(), spacing: 6),
            GridItem(.flexible(), spacing: 6),
        ]
        return LazyVGrid(columns: columns, spacing: 6) {
            ForEach(pinnedTabs) { tab in
                OrbitFavoriteTile(
                    tab: tab,
                    space: space,
                    model: model,
                    isActive: tab.id == selectedTabID
                )
            }
        }
        .padding(.bottom, 2)
    }

    // MARK: - Quiet `+ New Tab` Row

    private var newTabRow: some View {
        Button(action: onOpenCommandPalette) {
            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                    .frame(width: 18)

                Text("New Tab")
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(
                        isNewTabHovered
                            ? OrbitTokens.primaryInk(for: colorScheme)
                            : OrbitTokens.secondaryInk(for: colorScheme)
                    )

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(height: OrbitTokens.controlHeight)
            .background {
                if isNewTabHovered {
                    RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous)
                        .fill(OrbitTokens.hoverFill(for: colorScheme))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(OrbitTokens.microSpring) { isNewTabHovered = hovering }
        }
        .accessibilityIdentifier("orbit-sidebar-new-tab")
    }

    // MARK: - Ultra-Quiet Bottom Footer

    private var bottomFooter: some View {
        HStack(spacing: 4) {
            if spaces.count > 1 {
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    ForEach(spaces) { space in
                        OrbitFooterSpaceDot(
                            space: space,
                            isActive: space.id == activeSpace?.id
                        ) {
                            guard space.id != model.browser.selectedSpaceID else { return }
                            model.browser.selectSpace(space.id)
                            model.pages.selectSpace(accessController: model.spaceAccess)
                        }
                    }
                }
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
            }

            if !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked {
                OrbitAgentBeadsButton(
                    ohm: ohm,
                    controller: agentBeads,
                    activeDrawerThreadID: activeDrawerThreadID
                )
            }

            OrbitButton(
                systemImage: "plus",
                accessibilityLabel: "New Tab",
                action: onOpenCommandPalette
            )
        }
        .padding(.horizontal, OrbitTokens.bezel)
        .frame(height: 36)
    }
}

// MARK: - Favorites Tile (42 pt tall, 10 pt continuous radius)

private struct OrbitFavoriteTile: View {
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let isActive: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var isLoading: Bool {
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        return model.pages.residentPage(matching: assignment)?.live.isLoading == true
    }

    var body: some View {
        Button {
            model.browser.selectTab(tab.id)
            model.pages.select()
        } label: {
            OrbitTabFaviconView(
                tab: tab,
                favicons: model.browser.core.state.favicons,
                size: 20,
                cornerRadius: 5,
                isLoading: isLoading
            )
            .frame(maxWidth: .infinity)
            .frame(height: OrbitTokens.favoriteTileHeight)
            .background {
                RoundedRectangle(cornerRadius: OrbitTokens.favoriteTileRadius, style: .continuous)
                    .fill(OrbitTokens.favoriteTileFill(for: colorScheme, isActive: isActive, isHovered: isHovered))
            }
            .overlay {
                if isActive {
                    RoundedRectangle(cornerRadius: OrbitTokens.favoriteTileRadius, style: .continuous)
                        .strokeBorder(OrbitTokens.activeTabRim(for: colorScheme), lineWidth: 0.5)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: OrbitTokens.favoriteTileRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(OrbitTokens.microSpring) { isHovered = hovering }
        }
        .contextMenu {
            OrbitTabContextMenuContent(
                tab: tab,
                space: space,
                model: model,
                onClose: { OrbitTabActions.close(tab: tab, in: space, model: model) }
            )
        }
        .help(tab.shownTitle(in: model.browser.core.state))
        .accessibilityLabel(tab.shownTitle(in: model.browser.core.state))
    }
}

// MARK: - Recursive Folder & Tab Rows

private struct OrbitSidebarRowList: View {
    let rows: [SidebarRow]
    let space: SpaceModel
    let model: BrowserRootModel
    let tabsNamespace: Namespace.ID
    let selectedTabID: UUID?
    let activeSplitTabIDs: Set<UUID>
    let depth: Int

    var body: some View {
        ForEach(rows) { row in
            if row.kind == .folder, let folder = space.folders.model(row.id) {
                OrbitSidebarFolderRow(
                    folder: folder,
                    space: space,
                    model: model,
                    tabsNamespace: tabsNamespace,
                    selectedTabID: selectedTabID,
                    activeSplitTabIDs: activeSplitTabIDs,
                    depth: depth
                )
            } else if row.kind == .split {
                let members = row.members.compactMap { space.shownTab($0) }.filter { !$0.isStartPage }
                if !members.isEmpty {
                    OrbitInlineSplitTabRowView(
                        members: members,
                        space: space,
                        model: model,
                        tabsNamespace: tabsNamespace,
                        selectedTabID: selectedTabID
                    )
                    .padding(.leading, CGFloat(depth) * OrbitTokens.folderIndent)
                }
            } else if let tab = space.shownTab(row.id), !tab.isStartPage {
                OrbitTabRowView(
                    tab: tab,
                    space: space,
                    model: model,
                    layoutMode: .sidebar,
                    isActive: tab.id == selectedTabID,
                    isPartOfActiveSplit: activeSplitTabIDs.count > 1 && activeSplitTabIDs.contains(tab.id)
                )
                .padding(.leading, CGFloat(depth) * OrbitTokens.folderIndent)
            }
        }
    }
}

private struct OrbitSidebarFolderRow: View {
    let folder: FolderStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let tabsNamespace: Namespace.ID
    let selectedTabID: UUID?
    let activeSplitTabIDs: Set<UUID>
    let depth: Int

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var childRows: [SidebarRow] {
        space.sidebar.inside(folder.id).rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(OrbitTokens.disclosureSpring) {
                    _ = model.browser.setFolderCollapsed(folder.id, in: space.id, isCollapsed: !folder.isCollapsed)
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: folder.isCollapsed ? "folder" : "folder.fill")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                        .frame(width: 18)

                    Text(verbatim: folder.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 4)

                    if isHovered {
                        Image(systemName: folder.isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                    }
                }
                .padding(.horizontal, 7)
                .frame(height: OrbitTokens.controlHeight)
                .background {
                    if isHovered {
                        RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous)
                            .fill(OrbitTokens.hoverFill(for: colorScheme))
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.leading, CGFloat(depth) * OrbitTokens.folderIndent)
            .onHover { hovering in
                withAnimation(OrbitTokens.microSpring) { isHovered = hovering }
            }

            if !folder.isCollapsed, !childRows.isEmpty {
                OrbitSidebarRowList(
                    rows: childRows,
                    space: space,
                    model: model,
                    tabsNamespace: tabsNamespace,
                    selectedTabID: selectedTabID,
                    activeSplitTabIDs: activeSplitTabIDs,
                    depth: depth + 1
                )
            }
        }
    }
}

private struct OrbitFooterSpaceDot: View {
    let space: SpaceModel
    let isActive: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: space.settings.symbol.isEmpty ? "circle.fill" : space.settings.symbol)
                .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                .foregroundStyle(
                    isActive
                        ? OrbitTokens.primaryInk(for: colorScheme)
                        : OrbitTokens.secondaryInk(for: colorScheme).opacity(isHovered ? 0.9 : 0.6)
                )
                .frame(width: 26, height: 26)
                .background {
                    if isActive || isHovered {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(
                                isActive
                                    ? OrbitTokens.activeTabFill(for: colorScheme)
                                    : OrbitTokens.hoverFill(for: colorScheme)
                            )
                    }
                }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(OrbitTokens.microSpring) { isHovered = hovering }
        }
        .help(space.settings.name)
        .accessibilityLabel(space.settings.name)
    }
}
