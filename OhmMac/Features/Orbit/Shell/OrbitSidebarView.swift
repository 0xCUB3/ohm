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
    var presentsDownloadsPopover: Bool = true

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var headerWidth: CGFloat = 0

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
                    // Keep the Space switcher accessible so the user can leave or switch Spaces;
                    // the centered card owns the locked message.
                    OrbitSpacePickerView(model: model, style: .sidebarHeader)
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
                                Divider()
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
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            headerWidth = $0
        }
    }

    // MARK: - 40 pt Header Row

    private var usesCompactHeaderControls: Bool {
        !isFullScreen && !sidebarOnRight && headerWidth > 0 && headerWidth < 234
    }

    private var headerRow: some View {
        let isCompact = usesCompactHeaderControls
        let controlSize: CGFloat = isCompact ? 22 : OrbitTokens.controlHeight
        let controlIconSize: CGFloat = isCompact ? 12 : 13.5

        return ZStack {
            OrbitWindowDragArea()

            HStack(spacing: 0) {
                // Reserve traffic lights slot when they share the sidebar's top-left corner.
                if !isFullScreen && !sidebarOnRight {
                    Color.clear
                        .frame(width: OrbitTokens.trafficLightsSpacerWidth, height: OrbitTokens.controlHeight)
                        .allowsHitTesting(false)
                }

                OrbitButton(
                    systemImage: "sidebar.left",
                    accessibilityLabel: "Switch to Topbar",
                    size: controlSize,
                    iconSize: controlIconSize,
                    action: onToggleSidebar
                )

                Spacer(minLength: 0)

                OrbitDownloadsButton(
                    model: model,
                    arrowEdge: .bottom,
                    presentsPopover: presentsDownloadsPopover,
                    size: controlSize,
                    iconSize: controlIconSize
                )

                OrbitNavigationControls(
                    model: model,
                    isLocked: isActiveSpaceLocked,
                    size: controlSize,
                    iconSize: controlIconSize,
                    spacing: isCompact ? 0 : 2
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
                    .foregroundStyle(.secondary)
                    .frame(width: 18)

                Text("New Tab")
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(.secondary)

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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var isLoading: Bool {
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        return model.pages.residentPage(matching: assignment)?.live.isLoading == true
    }

    private var tileFill: Color {
        if isActive { return Color.primary.opacity(0.12) }
        if isHovered { return Color.primary.opacity(0.07) }
        return Color(nsColor: .controlBackgroundColor).opacity(0.62)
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
                fill: tileFill,
                activeRim: isActive ? Color(nsColor: .separatorColor).opacity(0.75) : nil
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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var isRenaming = false
    @State private var renameDraft = ""
    @State private var isConfirmingDeleteContents = false
    @FocusState private var isRenameFocused: Bool

    private var isSpaceLocked: Bool {
        model.spaceAccess.isLocked(space)
    }

    private var spaceAssignment: BrowserSpaceRuntimeAssignment {
        BrowserSpaceRuntimeAssignment(space: space)
    }

    private var childRows: [SidebarRow] {
        space.sidebar.inside(folder.id).rows
    }

    private var canAddNestedFolder: Bool {
        !isSpaceLocked && model.browser.canAddFolder(inside: folder.id, matching: spaceAssignment)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if isRenaming {
                    renameFieldRow
                } else {
                    folderButtonRow
                }
            }
            .padding(.leading, CGFloat(depth) * OrbitTokens.folderIndent)
            .onHover { hovering in
                withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) { isHovered = hovering }
            }
            .contextMenu {
                folderContextMenu
            }
            .confirmationDialog(
                "Delete “\(folder.title)” and its tabs?",
                isPresented: $isConfirmingDeleteContents,
                titleVisibility: .visible
            ) {
                Button("Delete Folder and Tabs", role: .destructive) {
                    guard !isSpaceLocked else { return }
                    if model.browser.deleteFolderAndContents(folder.id, matching: spaceAssignment) {
                        model.pages.reconcile()
                        model.pages.select()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Tabs inside this folder will be moved to your archive.")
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

    private var folderButtonRow: some View {
        Button {
            guard !isSpaceLocked else { return }
            withAnimation(reduceMotion ? nil : OrbitTokens.disclosureSpring) {
                _ = model.browser.setFolderCollapsed(folder.id, in: space.id, isCollapsed: !folder.isCollapsed)
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: folder.isCollapsed ? "folder" : "folder.fill")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)

                Text(verbatim: folder.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if isHovered {
                    Image(systemName: folder.isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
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
        .accessibilityValue(folder.isCollapsed ? "Collapsed" : "Expanded")
    }

    private var renameFieldRow: some View {
        HStack(spacing: 7) {
            Image(systemName: folder.isCollapsed ? "folder" : "folder.fill")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 18)

            TextField("Folder Name", text: $renameDraft)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, weight: .medium))
                .focused($isRenameFocused)
                .onSubmit(commitRename)
                .onExitCommand(perform: cancelRename)
                .onChange(of: isRenameFocused) { _, focused in
                    if !focused && isRenaming {
                        commitRename()
                    }
                }
        }
        .padding(.horizontal, 7)
        .frame(height: OrbitTokens.controlHeight)
        .background {
            RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous)
                .fill(Color.primary.opacity(0.08))
                .overlay {
                    RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.6), lineWidth: 1)
                }
        }
    }

    @ViewBuilder
    private var folderContextMenu: some View {
        if !isSpaceLocked {
            Group {
                Button(action: beginRename) {
                    Label("Rename", systemImage: "pencil")
                }

                if canAddNestedFolder {
                    Button {
                        guard !isSpaceLocked else { return }
                        let added = model.browser.addFolder(parentID: folder.id, matching: spaceAssignment)
                        if added != nil, folder.isCollapsed {
                            withAnimation(reduceMotion ? nil : OrbitTokens.disclosureSpring) {
                                _ = model.browser.setFolderCollapsed(folder.id, in: space.id, isCollapsed: false)
                            }
                        }
                    } label: {
                        Label("New Nested Folder", systemImage: "folder.badge.plus")
                    }
                }

                Button {
                    guard !isSpaceLocked else { return }
                    withAnimation(reduceMotion ? nil : OrbitTokens.disclosureSpring) {
                        _ = model.browser.setFolderCollapsed(folder.id, in: space.id, isCollapsed: !folder.isCollapsed)
                    }
                } label: {
                    Label(
                        folder.isCollapsed ? "Expand" : "Collapse",
                        systemImage: folder.isCollapsed ? "chevron.right" : "chevron.down"
                    )
                }

                Divider()

                Button(role: childRows.isEmpty ? .destructive : nil) {
                    guard !isSpaceLocked else { return }
                    _ = model.browser.deleteFolder(folder.id, in: space.id)
                } label: {
                    Label(
                        "Delete Folder",
                        systemImage: childRows.isEmpty ? "trash" : "folder.badge.minus"
                    )
                }

                if !childRows.isEmpty {
                    Button(role: .destructive) {
                        guard !isSpaceLocked else { return }
                        isConfirmingDeleteContents = true
                    } label: {
                        Label("Delete Folder and Tabs", systemImage: "trash")
                    }
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    private func beginRename() {
        guard !isSpaceLocked else { return }
        renameDraft = folder.title
        isRenaming = true
        Task { @MainActor in
            isRenameFocused = true
        }
    }

    private func commitRename() {
        guard isRenaming else { return }
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        isRenaming = false
        isRenameFocused = false
        guard !isSpaceLocked, !trimmed.isEmpty, trimmed != folder.title else { return }
        _ = model.browser.renameFolder(folder.id, in: space.id, title: trimmed)
    }

    private func cancelRename() {
        isRenaming = false
        isRenameFocused = false
        renameDraft = folder.title
    }
}
