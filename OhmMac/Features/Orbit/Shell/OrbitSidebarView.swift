import SwiftUI

/// The Space header, folders, actions and tabs share one icon and title column.
enum OrbitSidebarMetrics {
    static let iconSize: CGFloat = 16
    static let iconSpacing: CGFloat = 10
    static let rowInset: CGFloat = 10
    static let rowHeight: CGFloat = 34
    static let rowSpacing: CGFloat = 2
    static let rowRadius: CGFloat = 10
    static let titleFont = Font.system(size: 13, weight: .regular)
    static let rowShape = RoundedRectangle(cornerRadius: rowRadius, style: .continuous)
}

struct OrbitSidebarView: View {
    // MARK: - Variables

    let model: BrowserRootModel
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.colorScheme) private var colorScheme
    var editingLocation = false
    @AppStorage(BrowserTabLayout.storageKey) private var layout = BrowserTabLayout.standard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pageID: UUID?
    @State private var swipeOrigin: UUID?

    private var spaces: [SpaceModel] {
        model.browser.spaceModels.filter { !model.browser.isDeleting($0.id) }
    }

    private var activeID: UUID? { model.browser.shownSpace?.id }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 4) {
            if let space = model.browser.shownSpace {
                if layout.showsSidebar {
                    BrowserLocationButton(model: model, inSidebar: true)
                        .background(OrbitTokens.hoverFill(for: colorScheme), in: OrbitSidebarMetrics.rowShape)
                        .padding(.horizontal, 8)
                }
                if layout.showsSidebar, spaces.count > 1 {
                    spacePager
                } else {
                    spacePage(space)
                }
            }
        }
    }

    // MARK: - Actions - Spaces

    private var spacePager: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(spaces) { space in
                    spacePage(space)
                        .containerRelativeFrame(.horizontal)
                        .allowsHitTesting(activeID == space.id)
                        .accessibilityHidden(activeID != space.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.paging)
        .scrollDisabled(editingLocation)
        .scrollPosition(id: $pageID, anchor: .center)
        .onAppear { pageID = activeID }
        .onChange(of: activeID) { previous, selected in
            swipeOrigin = nil
            withAnimation(reduceMotion || previous == nil ? nil : .snappy) { pageID = selected }
        }
        // Only commit a user swipe once it settles. A menu or keyboard change cancels the gesture.
        .onScrollPhaseChange { _, phase in
            if phase == .interacting { swipeOrigin = activeID }
            if phase == .idle, let origin = swipeOrigin {
                swipeOrigin = nil
                guard origin == activeID, let pageID, spaces.contains(where: { $0.id == pageID }) else {
                    self.pageID = activeID
                    return
                }
                selectSpace(pageID)
            }
        }
    }

    private func selectSpace(_ id: UUID) {
        guard id != activeID, !editingLocation, !model.browser.isDeleting(id) else {
            pageID = activeID
            return
        }
        model.commandActions(windows: nil, layoutDirection: layoutDirection).selectSpace(id)
        if activeID != id { pageID = activeID }
    }

    @ViewBuilder
    private func spacePage(_ space: SpaceModel) -> some View {
        if model.spaceAccess.isLocked(space) {
            spacePicker(space).padding(8).frame(maxHeight: .infinity, alignment: .top)
        } else {
            sidebarList(in: space)
        }
    }

    private func spacePicker(_ space: SpaceModel) -> some View {
        OrbitSpacePickerView(model: model, style: .sidebarHeader, displayedSpace: space)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Actions - Tabs

    private func sidebarList(in space: SpaceModel) -> some View {
        let selectedTabID = model.browser.selectedTabID(in: space.id)
        let activeSplitTabIDs = Set(model.browser.cards(in: space).map(\.id))
        let savedRows = space.sidebar.section(.saved).rows
        let currentRows = space.sidebar.section(.current).rows
        let hasPins = !space.shownPins.isEmpty
        let hasSaved = !savedRows.isEmpty
        return ScrollView {
            LazyVStack(spacing: OrbitSidebarMetrics.rowSpacing) {
                if hasPins {
                    favoritesGrid(in: space)
                        .padding(.vertical, 4)
                }
                spacePicker(space)
                if hasSaved {
                    OrbitSidebarRowList(
                        rows: savedRows,
                        space: space,
                        model: model,
                        selectedTabID: selectedTabID,
                        activeSplitTabIDs: activeSplitTabIDs
                    )
                }

                if hasPins || hasSaved {
                    OrbitTabTrailingDropZone(
                        axis: .vertical, placement: .saved, folderID: nil, space: space, model: model, length: 20
                    )
                    .overlay { sidebarSeparator }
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

                let agents = model.agentTabGroups(in: space, ask: ohm?.intelligence?.ask)
                if !agents.isEmpty { OrbitAgentTabsSection(groups: agents, space: space, model: model) }
            }
            .padding(.horizontal, 8)
            .animation(
                reduceMotion ? nil : OrbitTokens.tabMotion,
                value: [savedRows.map(\.id), currentRows.map(\.id), space.shownPins.map(\.id)])
        }
    }

    private var sidebarSeparator: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor).opacity(0.6))
            .frame(height: 0.5)
            .padding(.horizontal, OrbitSidebarMetrics.rowInset)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func favoritesGrid(in space: SpaceModel) -> some View {
        let pins = space.shownPins
        let columns = max(1, min(4, pins.count))
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
            ForEach(pins) { tab in
                OrbitFavoriteTile(
                    height: 44,
                    tab: tab,
                    space: space,
                    model: model,
                    isActive: tab.id == model.browser.selectedTabID(in: space.id)
                )
            }
        }
    }

    private var newTabRow: some View {
        Button(action: model.openNewTab) {
            HStack(spacing: OrbitSidebarMetrics.iconSpacing) {
                Image(systemName: "plus")
                    .frame(width: OrbitSidebarMetrics.iconSize, height: OrbitSidebarMetrics.iconSize)
                Text("New Tab")
            }
            .font(OrbitSidebarMetrics.titleFont)
            .padding(.horizontal, OrbitSidebarMetrics.rowInset)
            .frame(maxWidth: .infinity, minHeight: OrbitSidebarMetrics.rowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarActionStyle())
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("orbit-sidebar-new-tab")
    }
}

struct SidebarActionStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                .primary.opacity(configuration.isPressed ? 0.12 : hovered ? 0.07 : 0),
                in: OrbitSidebarMetrics.rowShape
            )
            .onHover { hovered = $0 }
    }
}

struct SidebarSpaceIndicators: View {
    @Environment(\.colorScheme) private var colorScheme
    let model: BrowserRootModel
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        let spaces = model.browser.spaceModels.filter { !model.browser.isDeleting($0.id) }
        if spaces.count > 1 {
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(spaces) { space in
                            let selected = model.browser.shownSpace?.id == space.id
                            Button {
                                model.commandActions(windows: nil, layoutDirection: layoutDirection).selectSpace(
                                    space.id)
                            } label: {
                                Circle()
                                    .fill(
                                        selected
                                            ? (colorScheme == .dark ? Color.white : Color.black)
                                            : Color.gray.opacity(0.6)
                                    )
                                    .frame(width: 6, height: 6)
                                    .frame(width: 16, height: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(space.settings.name)
                            .accessibilityLabel(space.settings.name)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
                .defaultScrollAnchor(.center, for: .alignment)
                .scrollIndicators(.hidden)
                .frame(maxWidth: CGFloat(spaces.count) * 16)
                .frame(height: 24)
                .onChange(of: model.browser.shownSpace?.id, initial: true) { _, id in
                    if let id { reader.scrollTo(id, anchor: .center) }
                }
            }
        }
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
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var isLoading: Bool {
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        return model.pages.residentPage(matching: assignment)?.live.isLoading == true
    }

    private var tileFill: Color {
        if isActive {
            return colorScheme == .dark ? Color.white.opacity(0.18) : Color.white.opacity(0.72)
        }
        if isHovered {
            return colorScheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.50)
        }
        return OrbitTokens.hoverFill(for: colorScheme)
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
                size: OrbitSidebarMetrics.iconSize,
                cornerRadius: 4,
                isLoading: isLoading
            )
            .orbitSidebarFavoriteTileChrome(
                cornerRadius: OrbitSidebarMetrics.rowRadius,
                height: height,
                fill: tileFill,
                activeRim: isActive
                    ? (colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.07))
                    : nil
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

extension AnyTransition {
    /// A row leaves at once, and shows once the rows it parts have cleared its place. Fading with them, its title
    /// would lie over theirs.
    fileprivate static var sidebarRow: AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.12).delay(0.08)),
            removal: .opacity.animation(.linear(duration: 0.03)))
    }
}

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
            Group {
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
            .transition(.sidebarRow)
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
    @State private var isHovered = false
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
        VStack(spacing: OrbitSidebarMetrics.rowSpacing) {
            if isRenaming {
                renameFieldRow
            } else {
                Button {
                    isExpandedBinding.wrappedValue.toggle()
                } label: {
                    HStack(spacing: OrbitSidebarMetrics.iconSpacing) {
                        Image(systemName: folder.isCollapsed ? "folder.fill" : "folder")
                            .foregroundStyle(.secondary)
                            .frame(width: OrbitSidebarMetrics.iconSize, height: OrbitSidebarMetrics.iconSize)
                        HStack(spacing: 5) {
                            Text(verbatim: folder.title)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .rotationEffect(.degrees(folder.isCollapsed ? 0 : 90))
                                .opacity(isHovered ? 1 : 0)
                        }
                        Spacer(minLength: 0)
                    }
                    .font(OrbitSidebarMetrics.titleFont)
                    .padding(.horizontal, OrbitSidebarMetrics.rowInset)
                    .frame(height: OrbitSidebarMetrics.rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SidebarActionStyle())
                .onHover { isHovered = $0 }
                .accessibilityValue(folder.isCollapsed ? "Collapsed" : "Expanded")
                .contextMenu { folderContextMenu }
            }
            if !folder.isCollapsed {
                OrbitSidebarRowList(
                    rows: childRows, space: space, model: model, selectedTabID: selectedTabID,
                    activeSplitTabIDs: activeSplitTabIDs
                )
                .padding(.leading, 14)
                .transition(.sidebarRow)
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
        HStack(spacing: OrbitSidebarMetrics.iconSpacing) {
            Image(systemName: folder.isCollapsed ? "folder" : "folder.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: OrbitSidebarMetrics.iconSize, height: OrbitSidebarMetrics.iconSize)

            TextField("Folder Name", text: $renameDraft)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .font(.system(size: 13, weight: .semibold))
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
        .padding(.horizontal, OrbitSidebarMetrics.rowInset)
        .frame(height: OrbitSidebarMetrics.rowHeight)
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
