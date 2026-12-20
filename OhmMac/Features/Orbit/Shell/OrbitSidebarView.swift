import SwiftUI

/// Orbit's exact `236 pt` frosted Sidebar:
/// 1. `40 pt` header (`[traffic lights spacer] [sidebar.left]` leading, `[←] [→] [↻]` trailing)
/// 2. NO permanent URL bar
/// 3. 2-column Favorites grid (`32 pt` tall, `10 pt` continuous radius) when favorites exist
/// 4. Quiet Space header + collapsible Folders (`14 pt` indent) & inline split-tab rows + `0.5 pt` hairline
/// 5. Quiet `+ New Tab` row + vertical `30 pt` tab rows (`matchedGeometryEffect` matching Topbar)
/// 6. Agent-beads footer, rendered only while agent beads are visible (0 pt when idle)
///
/// The Sidebar stays mounted (clipped to 0 pt) while the Topbar shows, so its tab
/// rows are never the morph source: they follow the Topbar rows' geometry and
/// settle back into their own when the Topbar leaves.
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var spaces: [SpaceModel] {
        model.browser.spaceModels.filter { !model.browser.isDeleting($0.id) }
    }

    private var activeSpace: SpaceModel? {
        model.browser.shownSpace
    }

    private var isActiveSpaceLocked: Bool {
        guard let space = activeSpace else { return false }
        return model.spaceAccess.isLocked(space)
    }

    private var selectedTabID: UUID? {
        guard !isActiveSpaceLocked else { return nil }
        return model.browser.shownTab?.id
    }

    private var activeSplitTabIDs: Set<UUID> {
        guard !isActiveSpaceLocked else { return [] }
        return Set(model.browser.shownCards.map(\.id))
    }

    private var pinnedTabs: [TabStateModel] {
        guard !isActiveSpaceLocked else { return [] }
        return activeSpace?.shownPins ?? []
    }

    private var savedRows: [SidebarRow] {
        guard !isActiveSpaceLocked else { return [] }
        return activeSpace?.sidebar.section(.saved).rows ?? []
    }

    private var currentRows: [SidebarRow] {
        guard !isActiveSpaceLocked else { return [] }
        return activeSpace?.sidebar.section(.current).rows ?? []
    }

    var body: some View {
        VStack(spacing: 0) {
            headerRow

            if let space = activeSpace {
                if isActiveSpaceLocked {
                    VStack(alignment: .leading, spacing: 8) {
                        // Keep the Space switcher accessible so the user can leave or switch Spaces.
                        OrbitSpacePickerView(model: model, style: .sidebarHeader)

                        VStack(spacing: 8) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                            Text("Locked")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 36)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("orbit-sidebar-locked-placeholder")
                    }
                    .padding(.horizontal, OrbitTokens.bezel)
                    .padding(.top, 6)
                    Spacer(minLength: 0)
                } else {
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
                                    OrbitTabTrailingDropZone(
                                        axis: .vertical,
                                        placement: .saved,
                                        folderID: nil,
                                        space: space,
                                        model: model,
                                        length: 10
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
                                OrbitTabTrailingDropZone(
                                    axis: .vertical,
                                    placement: .current,
                                    folderID: nil,
                                    space: space,
                                    model: model,
                                    length: 40
                                )
                            }
                        }
                        .padding(.horizontal, OrbitTokens.bezel)
                        .padding(.top, 6)
                        .padding(.bottom, 12)
                    }
                    .orbitScrollEdgeFade(top: 10, bottom: 14)
                }
            } else {
                Spacer(minLength: 0)
            }

            if showsAgentFooter {
                bottomFooter
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : OrbitTokens.microSpring, value: showsAgentFooter)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 40 pt Header Row

    private var headerRow: some View {
        let locked = isActiveSpaceLocked
        let activePage = locked ? nil : model.pages.activePage
        let isLoading = activePage?.live.isLoading == true

        return ZStack {
            OrbitWindowDragArea()

            HStack(spacing: 2) {
                // Reserve traffic lights slot when they share the sidebar's top-left corner.
                if !isFullScreen && !sidebarOnRight {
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
                    isEnabled: !locked && model.pages.canGoBack,
                    action: {
                        guard !isActiveSpaceLocked else { return }
                        model.pages.goBack()
                    }
                )
                OrbitButton(
                    systemImage: "arrow.right",
                    accessibilityLabel: "Forward",
                    isEnabled: !locked && model.pages.canGoForward,
                    action: {
                        guard !isActiveSpaceLocked else { return }
                        model.pages.goForward()
                    }
                )
                OrbitButton(
                    systemImage: isLoading ? "xmark" : "arrow.clockwise",
                    accessibilityLabel: isLoading ? "Stop Loading" : "Reload",
                    isEnabled: activePage != nil,
                    action: {
                        guard !isActiveSpaceLocked else { return }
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
                    .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(height: OrbitTokens.controlHeight)
        }
        .buttonStyle(
            OrbitPressButtonStyle(
                pressedScale: 0.985,
                cornerRadius: OrbitTokens.tabCornerRadius,
                showsHoverFill: true
            )
        )
        .accessibilityIdentifier("orbit-sidebar-new-tab")
    }

    // MARK: - Ultra-Quiet Bottom Footer (Dedicated to Agent Activity — 0 pt when idle)

    private var isOnAskTab: Bool {
        model.isShowingAskSurface
    }

    /// Mirrors `OrbitAgentBeadsButton`'s visibility so the footer takes no space when idle or on Ask tab.
    private var showsAgentFooter: Bool {
        guard !model.browser.isPrivateBrowsing, !model.selectedSpaceIsLocked, !isOnAskTab else { return false }
        if agentBeads.isCardPresented { return true }
        return !agentBeads.statusThreads(
            in: ohm?.intelligence?.ask,
            currentSpaceID: activeSpace?.id
        ).isEmpty
    }

    private var bottomFooter: some View {
        HStack(spacing: 4) {
            Spacer(minLength: 0)
            OrbitAgentBeadsButton(
                ohm: ohm,
                controller: agentBeads,
                activeDrawerThreadID: activeDrawerThreadID,
                currentSpaceID: activeSpace?.id,
                isOnAskTab: isOnAskTab
            )
        }
        .padding(.horizontal, OrbitTokens.bezel)
        .frame(height: 36)
    }
}

// MARK: - Favorites Tile (32 pt tall, 10 pt continuous radius)

private struct OrbitFavoriteTile: View {
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let isActive: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var isLoading: Bool {
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        return model.pages.residentPage(matching: assignment)?.live.isLoading == true
    }

    var body: some View {
        let title = tab.shownTitle(in: model.browser.core.state)
        Button {
            model.browser.selectTab(tab.id)
            model.pages.select()
        } label: {
            HStack(spacing: 6) {
                let icons = model.browser.core.state.favicons
                if isLoading || icons.icon(of: tab.id) != nil || tab.emojiIcon != nil {
                    OrbitTabFaviconView(tab: tab, favicons: icons, size: 14, isLoading: isLoading)
                }
                Text(verbatim: title)
                    .font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .padding(.horizontal, 6)
            .orbitSidebarFavoriteTileChrome(
                cornerRadius: OrbitTokens.favoriteTileRadius,
                height: OrbitTokens.favoriteTileHeight,
                fill: OrbitTokens.favoriteTileFill(for: colorScheme, isActive: isActive, isHovered: isHovered),
                activeRim: isActive ? OrbitTokens.activeTabRim(for: colorScheme) : nil
            )
        }
        .buttonStyle(OrbitFavoriteTileButtonStyle(pressedScale: 0.97))
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) { isHovered = hovering }
        }
        .contextMenu {
            OrbitTabContextMenuContent(
                tab: tab,
                space: space,
                model: model,
                onClose: { OrbitTabActions.close(tab: tab, in: space, model: model) }
            )
        }
        .help(title)
        .accessibilityLabel(title)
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
                let members = row.members.compactMap { space.shownTab($0) }
                if !members.isEmpty {
                    OrbitInlineSplitTabRowView(
                        members: members,
                        space: space,
                        model: model,
                        tabsNamespace: tabsNamespace,
                        selectedTabID: selectedTabID,
                        isMorphSource: false
                    )
                    .padding(.leading, CGFloat(depth) * OrbitTokens.folderIndent)
                }
            } else if let tab = space.shownTab(row.id) {
                OrbitTabRowView(
                    tab: tab,
                    space: space,
                    model: model,
                    layoutMode: .sidebar,
                    isActive: tab.id == selectedTabID,
                    isPartOfActiveSplit: activeSplitTabIDs.count > 1 && activeSplitTabIDs.contains(tab.id),
                    tabsNamespace: tabsNamespace,
                    isMorphSource: false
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var childRows: [SidebarRow] {
        space.sidebar.inside(folder.id).rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(reduceMotion ? nil : OrbitTokens.disclosureSpring) {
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
            }
            .buttonStyle(
                OrbitPressButtonStyle(
                    pressedScale: 0.985,
                    cornerRadius: OrbitTokens.tabCornerRadius,
                    showsHoverFill: true
                )
            )
            .padding(.leading, CGFloat(depth) * OrbitTokens.folderIndent)
            .onHover { hovering in
                withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) { isHovered = hovering }
            }
            .accessibilityValue(folder.isCollapsed ? "Collapsed" : "Expanded")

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
