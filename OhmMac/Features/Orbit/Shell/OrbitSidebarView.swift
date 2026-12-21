import SwiftUI

struct OrbitSidebarView: View {
    // MARK: - Variables

    let model: BrowserRootModel
    var editingLocation = false
    @AppStorage(BrowserTabLayout.storageKey) private var layout = BrowserTabLayout.standard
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

    // MARK: - Body

    var body: some View {
        VStack(spacing: 4) {
            if let space = activeSpace {
                if layout.showsSidebar {
                    BrowserLocationButton(model: model, inSidebar: true)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
                        .padding(.horizontal, 8)
                        .opacity(editingLocation ? 0 : 1)
                        .accessibilityHidden(editingLocation)
                }
                if isActiveSpaceLocked {
                    spacePicker
                } else {
                    sidebarList(in: space)
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Actions - Tabs

    private var spacePicker: some View {
        OrbitSpacePickerView(model: model, style: .sidebarHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sidebarList(in space: SpaceModel) -> some View {
        ScrollView {
            LazyVStack(spacing: 3) {
                spacePicker.padding(.vertical, 6)
                if !pinnedTabs.isEmpty {
                    favoritesGrid(in: space)
                        .padding(.bottom, 6)
                }

                if !savedRows.isEmpty {
                    OrbitSidebarRowList(
                        rows: savedRows,
                        space: space,
                        model: model,
                        selectedTabID: selectedTabID,
                        activeSplitTabIDs: activeSplitTabIDs
                    )
                }

                if !pinnedTabs.isEmpty || !savedRows.isEmpty {
                    OrbitTabTrailingDropZone(
                        axis: .vertical, placement: .saved, folderID: nil, space: space, model: model, length: 12
                    )
                    .overlay { Divider().allowsHitTesting(false) }
                }

                newTabRow

                OrbitSidebarRowList(
                    rows: currentRows,
                    space: space,
                    model: model,
                    selectedTabID: selectedTabID,
                    activeSplitTabIDs: activeSplitTabIDs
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
            .padding(.horizontal, 8)
        }
    }

    private func favoritesGrid(in space: SpaceModel) -> some View {
        let pins = pinnedTabs
        return VStack(spacing: 6) {
            favoriteRows(pins.prefix(8), columns: 4, height: 32, space: space)
            if pins.count > 8 {
                favoriteRows(pins.dropFirst(8), columns: 2, height: 46, space: space)
            }
        }
    }

    private func favoriteRows(_ tabs: ArraySlice<TabStateModel>, columns: Int, height: CGFloat, space: SpaceModel)
        -> some View
    {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
            ForEach(tabs) { tab in
                OrbitFavoriteTile(
                    height: height, tab: tab,
                    space: space,
                    model: model,
                    isActive: tab.id == selectedTabID
                )
            }
        }
    }

    private var newTabRow: some View {
        Button(action: model.openNewTab) {
            HStack(spacing: 9) {
                Image(systemName: "plus").frame(width: 16)
                Text("New Tab")
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarActionStyle())
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("orbit-sidebar-new-tab")
    }
}

private struct SidebarActionStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                .primary.opacity(configuration.isPressed ? 0.12 : hovered ? 0.07 : 0),
                in: RoundedRectangle(cornerRadius: 8)
            )
            .onHover { hovered = $0 }
    }
}

// MARK: - Favorites Tile

private struct OrbitFavoriteTile: View {
    // MARK: - Variables

    let height: CGFloat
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
        if isActive { return .primary.opacity(0.22) }
        return .primary.opacity(isHovered ? 0.16 : 0.10)
    }

    // MARK: - Body

    var body: some View {
        let title = tab.shownTitle(in: model.browser.core.state)
        Button {
            model.browser.selectTab(tab.id)
            model.pages.select()
        } label: {
            OrbitTabFaviconView(
                tab: tab,
                favicons: model.browser.core.state.favicons,
                size: height > 32 ? 20 : 17,
                cornerRadius: 4,
                isLoading: isLoading
            )
            .orbitSidebarFavoriteTileChrome(
                cornerRadius: height > 32 ? OrbitTokens.favoriteTileRadius : 7,
                height: height,
                fill: tileFill,
                activeRim: isActive ? Color(nsColor: .separatorColor).opacity(0.75) : nil
            )
        }
        .buttonStyle(OrbitFavoriteTileButtonStyle(pressedScale: 0.97))
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) { isHovered = hovering }
        }
        .draggable(
            OrbitTabDragTracker.shared.beginDrag(
                BrowserTabDragItem(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
            )
        )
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
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

// MARK: - Recursive Folder & Tab Rows

private struct OrbitSidebarRowList: View {
    // MARK: - Variables

    let rows: [SidebarRow]
    let space: SpaceModel
    let model: BrowserRootModel
    let selectedTabID: UUID?
    let activeSplitTabIDs: Set<UUID>

    // MARK: - Body

    var body: some View {
        ForEach(rows) { row in
            if row.kind == .folder, let folder = space.folders.model(row.id) {
                OrbitSidebarFolderRow(
                    folder: folder,
                    space: space,
                    model: model,
                    selectedTabID: selectedTabID,
                    activeSplitTabIDs: activeSplitTabIDs
                )
            } else if row.kind == .split {
                let members = row.members.compactMap { space.shownTab($0) }
                if !members.isEmpty {
                    OrbitInlineSplitTabRowView(
                        members: members,
                        space: space,
                        model: model,
                        selectedTabID: selectedTabID
                    )
                }
            } else if let tab = space.shownTab(row.id) {
                OrbitTabRowView(
                    tab: tab,
                    space: space,
                    model: model,
                    layoutMode: .sidebar,
                    isActive: tab.id == selectedTabID,
                    isPartOfActiveSplit: activeSplitTabIDs.count > 1 && activeSplitTabIDs.contains(tab.id)
                )
            }
        }
    }
}

private struct OrbitSidebarFolderRow: View {
    // MARK: - Variables

    let folder: FolderStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let selectedTabID: UUID?
    let activeSplitTabIDs: Set<UUID>

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isRenaming = false
    @State private var renameDraft = ""
    @State private var isConfirmingDeleteContents = false
    @State private var pendingDeletionSnapshot: Set<UUID>?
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
        !isSpaceLocked && !folder.isGroup && model.browser.canAddFolder(inside: folder.id, matching: spaceAssignment)
    }

    private var isExpandedBinding: Binding<Bool> {
        Binding(
            get: { !folder.isCollapsed },
            set: { expanded in
                guard !isSpaceLocked else { return }
                withAnimation(reduceMotion ? nil : OrbitTokens.disclosureSpring) {
                    _ = model.browser.setFolderCollapsed(folder.id, in: space.id, isCollapsed: !expanded)
                }
            }
        )
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 2) {
            if isRenaming {
                renameFieldRow
            } else {
                Button {
                    isExpandedBinding.wrappedValue.toggle()
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: folder.isCollapsed ? "folder" : "folder.fill")
                            .frame(width: 16)
                        Text(verbatim: folder.title).lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: folder.isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    .font(.body.weight(.medium))
                    .padding(.horizontal, 6)
                    .frame(height: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SidebarActionStyle())
                .accessibilityValue(folder.isCollapsed ? "Collapsed" : "Expanded")
                .contextMenu { folderContextMenu }
            }
            if !folder.isCollapsed {
                OrbitSidebarRowList(
                    rows: childRows, space: space, model: model, selectedTabID: selectedTabID,
                    activeSplitTabIDs: activeSplitTabIDs
                )
                .padding(.leading, 14)
            }
        }
        .confirmationDialog(
            "Delete “\(folder.title)” and its tabs?",
            isPresented: $isConfirmingDeleteContents,
            titleVisibility: .visible
        ) {
            Button("Delete Folder and Tabs", role: .destructive) {
                let snapshot = pendingDeletionSnapshot
                pendingDeletionSnapshot = nil
                guard !isSpaceLocked, !folder.isGroup, let snapshot else { return }
                let currentTabs = descendantTabIDs(in: folder.id)
                guard currentTabs == snapshot else {
                    model.chrome.showNotice(
                        BrowserNotice(
                            message: String(localized: "Folder contents changed. Please try again."),
                            systemImage: "info.circle"
                        )
                    )
                    return
                }
                if model.browser.deleteFolderAndContents(folder.id, matching: spaceAssignment) {
                    model.pages.reconcile()
                    model.pages.select()
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDeletionSnapshot = nil
            }
        } message: {
            Text("Tabs inside this folder will be moved to your archive.")
        }
        .onChange(of: isSpaceLocked) { _, locked in
            if locked {
                cancelRename()
                clearPendingDeletion()
            }
        }
        .onDisappear {
            cancelRename()
            clearPendingDeletion()
        }
    }

    // MARK: - Actions - Subviews & Menus

    private var renameFieldRow: some View {
        HStack(spacing: 7) {
            Image(systemName: folder.isCollapsed ? "folder" : "folder.fill")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 18)

            TextField("Folder Name", text: $renameDraft)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .font(.system(size: 12.5, weight: .medium))
                .focused($isRenameFocused)
                .defaultFocus($isRenameFocused, true)
                .onAppear { isRenameFocused = true }
                .onSubmit(commitRename)
                .onExitCommand(perform: cancelRename)
                .onChange(of: isRenameFocused) { _, focused in
                    if !focused && isRenaming {
                        commitRename()
                    }
                }
        }
        .frame(height: OrbitTokens.controlHeight)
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

                if folder.isGroup {
                    Button {
                        guard !isSpaceLocked else { return }
                        _ = model.browser.deleteFolder(folder.id, matching: spaceAssignment)
                    } label: {
                        Label("Ungroup", systemImage: FolderMenuAction.ungroup.symbol)
                    }
                } else {
                    let descendantTabs = descendantTabIDs(in: folder.id)
                    Button(role: childRows.isEmpty ? .destructive : nil) {
                        guard !isSpaceLocked else { return }
                        _ = model.browser.deleteFolder(folder.id, matching: spaceAssignment)
                    } label: {
                        Label(
                            "Delete Folder",
                            systemImage: childRows.isEmpty ? "trash" : "folder.badge.minus"
                        )
                    }

                    if !descendantTabs.isEmpty {
                        Button(role: .destructive) {
                            guard !isSpaceLocked, !folder.isGroup else { return }
                            let tabs = descendantTabIDs(in: folder.id)
                            guard !tabs.isEmpty else { return }
                            pendingDeletionSnapshot = tabs
                            isConfirmingDeleteContents = true
                        } label: {
                            Label("Delete Folder and Tabs", systemImage: "trash")
                        }
                    }
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    // MARK: - Actions - Mutations

    private func descendantTabIDs(in folderID: UUID) -> Set<UUID> {
        var result: Set<UUID> = []
        var visited: Set<UUID> = []
        var stack: [UUID] = [folderID]
        while let current = stack.popLast() {
            guard visited.insert(current).inserted else { continue }
            for row in space.sidebar.inside(current).rows {
                if row.kind == .folder {
                    stack.append(row.id)
                } else if row.kind == .split {
                    result.formUnion(row.members)
                } else {
                    result.insert(row.id)
                }
            }
        }
        return result
    }

    private func beginRename() {
        guard !isSpaceLocked, !isRenaming else { return }
        renameDraft = folder.title
        isRenaming = true
    }

    private func commitRename() {
        guard isRenaming else { return }
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        isRenaming = false
        isRenameFocused = false
        guard !isSpaceLocked, !trimmed.isEmpty, trimmed != folder.title else { return }
        _ = model.browser.renameFolder(folder.id, matching: spaceAssignment, title: trimmed)
    }

    private func cancelRename() {
        guard isRenaming else { return }
        isRenaming = false
        isRenameFocused = false
        renameDraft = folder.title
    }

    private func clearPendingDeletion() {
        pendingDeletionSnapshot = nil
        isConfirmingDeleteContents = false
    }
}
