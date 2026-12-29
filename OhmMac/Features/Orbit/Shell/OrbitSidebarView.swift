import SwiftUI

// MARK: - Types

/// The Space header, folders, actions and tabs share one icon and title column.
enum OrbitSidebarMetrics {
    static let iconSize: CGFloat = 16
    static let iconSpacing: CGFloat = 10
    static let rowInset: CGFloat = 10
    static let rowHeight: CGFloat = 34
    static let rowSpacing: CGFloat = 2
    static let fieldHeight: CGFloat = 36
    static let rowRadius: CGFloat = 10
    static let folderIndent: CGFloat = 14
    static let titleFont = Font.system(size: 13, weight: .regular)
    static let folderTitleFont = Font.system(size: 13, weight: .medium)
    static let rowShape = RoundedRectangle(cornerRadius: rowRadius, style: .continuous)
}

private struct FlattenedSidebarItem: Identifiable {
    let row: SidebarRow
    let depth: Int

    var id: UUID { row.id }
}

@MainActor
private final class SidebarRowCache {
    struct FolderSnapshot {
        let id: UUID
        let folder: FolderStateModel?
        let isCollapsed: Bool
        let rows: [SidebarRow]
    }

    struct Entry {
        let savedRows: [SidebarRow]
        let currentRows: [SidebarRow]
        let folders: [FolderSnapshot]
        let savedItems: [FlattenedSidebarItem]
        let currentItems: [FlattenedSidebarItem]
        var listsAgentsTab: Bool
        var filteredSavedItems: [FlattenedSidebarItem]
        var filteredCurrentItems: [FlattenedSidebarItem]
        var hasListedSavedRow: Bool
        var pinIDs: [UUID]
        var savedFingerprint: Int
        var currentFingerprint: Int
        var pinFingerprint: Int
    }

    private var entries: [UUID: Entry] = [:]
    /// Where each Space's tabs were scrolled to.
    var offsets: [UUID: CGFloat] = [:]

    func entry(
        for space: SpaceModel, savedRows: [SidebarRow], currentRows: [SidebarRow], pins: [TabStateModel],
        listsAgentsTab: Bool, isAgentsTab: (SidebarRow) -> Bool
    ) -> Entry {
        if var cached = entries[space.id],
            cached.savedRows == savedRows,
            cached.currentRows == currentRows,
            Self.foldersMatch(cached.folders, in: space)
        {
            var mutated = false
            if cached.listsAgentsTab != listsAgentsTab {
                cached.listsAgentsTab = listsAgentsTab
                cached.filteredSavedItems = cached.savedItems.filter { listsAgentsTab || !isAgentsTab($0.row) }
                cached.filteredCurrentItems = cached.currentItems.filter { listsAgentsTab || !isAgentsTab($0.row) }
                cached.hasListedSavedRow = savedRows.contains { listsAgentsTab || !isAgentsTab($0) }
                cached.savedFingerprint = Self.itemsFingerprint(cached.filteredSavedItems)
                cached.currentFingerprint = Self.itemsFingerprint(cached.filteredCurrentItems)
                mutated = true
            }
            if !Self.pinIDsMatch(cached.pinIDs, pins: pins) {
                cached.pinIDs = pins.map(\.id)
                cached.pinFingerprint = Self.pinsFingerprint(pins)
                mutated = true
            }
            if mutated { entries[space.id] = cached }
            return cached
        }
        var visitedFolders: Set<UUID> = []
        var folders: [FolderSnapshot] = []
        let savedItems = Self.flatten(savedRows, in: space, visited: &visitedFolders, folders: &folders)
        let currentItems = Self.flatten(currentRows, in: space, visited: &visitedFolders, folders: &folders)
        let filteredSavedItems = savedItems.filter { listsAgentsTab || !isAgentsTab($0.row) }
        let filteredCurrentItems = currentItems.filter { listsAgentsTab || !isAgentsTab($0.row) }
        let hasListedSavedRow = savedRows.contains { listsAgentsTab || !isAgentsTab($0) }
        let built = Entry(
            savedRows: savedRows, currentRows: currentRows, folders: folders, savedItems: savedItems,
            currentItems: currentItems, listsAgentsTab: listsAgentsTab, filteredSavedItems: filteredSavedItems,
            filteredCurrentItems: filteredCurrentItems, hasListedSavedRow: hasListedSavedRow,
            pinIDs: pins.map(\.id), savedFingerprint: Self.itemsFingerprint(filteredSavedItems),
            currentFingerprint: Self.itemsFingerprint(filteredCurrentItems),
            pinFingerprint: Self.pinsFingerprint(pins))
        entries[space.id] = built
        return built
    }

    func prune(keeping spaces: [SpaceModel]) {
        guard max(entries.count, offsets.count) > spaces.count else { return }
        let ids = Set(spaces.map(\.id))
        entries = entries.filter { ids.contains($0.key) }
        offsets = offsets.filter { ids.contains($0.key) }
    }

    private static func foldersMatch(_ snapshots: [FolderSnapshot], in space: SpaceModel) -> Bool {
        for snapshot in snapshots {
            let current = space.folders.model(snapshot.id)
            guard current === snapshot.folder else { return false }
            guard let current else { continue }
            guard current.isCollapsed == snapshot.isCollapsed else { return false }
            if !current.isCollapsed && space.sidebar.inside(current.id).rows != snapshot.rows { return false }
        }
        return true
    }

    private static func pinIDsMatch(_ cached: [UUID], pins: [TabStateModel]) -> Bool {
        guard cached.count == pins.count else { return false }
        for index in pins.indices where cached[index] != pins[index].id { return false }
        return true
    }

    private static func itemsFingerprint(_ items: [FlattenedSidebarItem]) -> Int {
        var hasher = Hasher()
        hasher.combine(items.count)
        for item in items {
            hasher.combine(item.id)
            hasher.combine(item.depth)
        }
        return hasher.finalize()
    }

    private static func pinsFingerprint(_ pins: [TabStateModel]) -> Int {
        var hasher = Hasher()
        hasher.combine(pins.count)
        for pin in pins { hasher.combine(pin.id) }
        return hasher.finalize()
    }

    private static func flatten(
        _ rows: [SidebarRow], in space: SpaceModel, depth: Int = 0, visited: inout Set<UUID>,
        folders: inout [FolderSnapshot]
    ) -> [FlattenedSidebarItem] {
        var result: [FlattenedSidebarItem] = []
        result.reserveCapacity(rows.count)
        for row in rows {
            result.append(FlattenedSidebarItem(row: row, depth: depth))
            guard row.kind == .folder else { continue }
            let folder = space.folders.model(row.id)
            guard let folder else {
                folders.append(FolderSnapshot(id: row.id, folder: nil, isCollapsed: false, rows: []))
                continue
            }
            guard !folder.isCollapsed, visited.insert(folder.id).inserted else {
                if folder.isCollapsed {
                    folders.append(FolderSnapshot(id: folder.id, folder: folder, isCollapsed: true, rows: []))
                }
                continue
            }
            let childRows = space.sidebar.inside(folder.id).rows
            folders.append(FolderSnapshot(id: folder.id, folder: folder, isCollapsed: false, rows: childRows))
            if !childRows.isEmpty {
                result.append(
                    contentsOf: flatten(childRows, in: space, depth: depth + 1, visited: &visited, folders: &folders))
            }
        }
        return result
    }
}

@MainActor
private func visibleSpaces(in browser: BrowserStore) -> [SpaceModel] {
    browser.spaceModels.filter { !browser.isDeleting($0.id) }
}

// MARK: - Sidebar View

struct OrbitSidebarView: View {
    // MARK: - Static Variables

    private static let favoriteColumns: [Int: [GridItem]] = Dictionary(
        uniqueKeysWithValues: (2...4).map { ($0, Array(repeating: GridItem(.flexible(), spacing: 8), count: $0)) })

    // MARK: - Variables

    let model: BrowserRootModel
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.layoutDirection) private var layoutDirection
    var paletteController: OrbitCommandPaletteController?
    /// Goes back to the page the Space showed before its Agents tab.
    let showTabs: () -> Void
    let showAgents: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pageID: UUID?
    @State private var swipeOrigin: UUID?
    @State private var listWidth: CGFloat?
    @State private var rowCache = SidebarRowCache()

    private var activeID: UUID? { model.browser.shownSpace?.id }

    // MARK: - Initializers

    init(
        model: BrowserRootModel, paletteController: OrbitCommandPaletteController? = nil,
        showTabs: @escaping () -> Void, showAgents: @escaping () -> Void
    ) {
        self.model = model
        self.paletteController = paletteController
        self.showTabs = showTabs
        self.showAgents = showAgents
        _pageID = State(initialValue: model.browser.shownSpace?.id)
    }

    // MARK: - Body

    var body: some View {
        let spaces = visibleSpaces(in: model.browser)
        rowCache.prune(keeping: spaces)
        return VStack(spacing: 4) {
            if let space = model.browser.shownSpace {
                BrowserLocationButton(model: model, inSidebar: true)
                    .modifier(SidebarFieldSurface())
                    .padding(.horizontal, 8)
                if spaces.count > 1 { spacePager(spaces) } else { spacePage(space).id(space.id) }
            }
        }
    }

    // MARK: - Actions - Spaces

    private func spacePager(_ spaces: [SpaceModel]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(spaces) { space in
                    spacePage(space)
                        // The page slides in whole without re-laying out its texts per frame.
                        .transaction(value: activeID) { $0.animation = nil }
                        .containerRelativeFrame(.horizontal)
                        .allowsHitTesting(activeID == space.id).accessibilityHidden(activeID != space.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden).scrollTargetBehavior(.paging)
        .modifier(OrbitSpacePagerScrollLock(paletteController: paletteController))
        .scrollPosition(id: $pageID, anchor: .center)
        .onAppear { pageID = activeID }
        .onChange(of: activeID) { previous, selected in
            swipeOrigin = nil
            withAnimation(reduceMotion || previous == nil ? nil : .snappy) { pageID = selected }
        }
        // Only commit a user swipe once it settles. A menu or keyboard change cancels the gesture.
        .onScrollPhaseChange { _, phase in
            if phase == .interacting { swipeOrigin = activeID }
            guard phase == .idle, let origin = swipeOrigin else { return }
            swipeOrigin = nil
            guard origin == activeID, let pageID, spaces.contains(where: { $0.id == pageID }) else {
                self.pageID = activeID
                return
            }
            selectSpace(pageID)
        }
    }

    private func selectSpace(_ id: UUID) {
        guard id != activeID, paletteController?.isPresented != true, !model.browser.isDeleting(id) else {
            pageID = activeID
            return
        }
        model.commandActions(windows: nil, layoutDirection: layoutDirection).selectSpace(id)
        if activeID != id { pageID = activeID }
    }

    /// The Space's name, the way between its tabs and its agents, and whichever of the two shows. Only that changes, in
    /// place, as sliding is for going from Space to Space.
    private func spacePage(_ space: SpaceModel) -> some View {
        let agents = model.offersAgents(in: space) ? ohm : nil
        let showsAgents = agents != nil && model.isShowingAgents(in: space)
        return VStack(spacing: 6) {
            VStack(spacing: 6) {
                OrbitSpacePickerView(model: model, style: .sidebarHeader, displayedSpace: space)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let agents {
                    OrbitSidebarSwitch(
                        space: space, showsAgents: showsAgents, ohm: agents, showTabs: showTabs,
                        showAgents: showAgents)
                }
            }
            .padding(.horizontal, 8)
            if model.spaceAccess.isLocked(space) {
                Spacer(minLength: 0)
            } else {
                ZStack {
                    if showsAgents, let agents {
                        OrbitSidebarChats(space: space, model: model, ohm: agents).transition(.opacity)
                    } else {
                        sidebarList(in: space, listsAgentsTab: agents == nil).transition(.opacity)
                    }
                }
                .animation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion), value: showsAgents)
            }
        }
        .padding(.top, 4)
    }

    // MARK: - Actions - Tabs

    /// Whether `row` is the Agents tab on its own, which the switch above stands for.
    private func isAgentsTab(_ row: SidebarRow, in space: SpaceModel) -> Bool {
        row.kind == .tab && space.shownTab(row.id)?.nativeView == .ask
    }

    private func sidebarList(in space: SpaceModel, listsAgentsTab: Bool) -> some View {
        let selectedTabID = model.browser.selectedTabID(in: space.id)
        let cards = model.browser.cards(in: space)
        let splitCardIDs = cards.count > 1 ? Set(cards.map(\.id)) : []
        let savedRows = space.sidebar.section(.saved).rows
        let currentRows = space.sidebar.section(.current).rows
        let pins = space.shownPins
        let cached = rowCache.entry(
            for: space, savedRows: savedRows, currentRows: currentRows, pins: pins,
            listsAgentsTab: listsAgentsTab, isAgentsTab: { isAgentsTab($0, in: space) })
        let rowMotion = reduceMotion ? nil : OrbitTokens.tabMotion
        return SidebarTabsScroll(spaceID: space.id, cache: rowCache) {
            LazyVStack(spacing: OrbitSidebarMetrics.rowSpacing) {
                if !pins.isEmpty {
                    favoritesGrid(pins: pins, in: space, selectedTabID: selectedTabID)
                        .padding(.vertical, 4)
                        .animation(rowMotion, value: cached.pinFingerprint)
                }
                Group {
                    ForEach(cached.filteredSavedItems) { item in
                        sidebarItemView(item, space: space, selectedTabID: selectedTabID, splitCardIDs: splitCardIDs)
                    }
                }
                .animation(rowMotion, value: cached.savedFingerprint)
                if !pins.isEmpty || cached.hasListedSavedRow {
                    OrbitTabTrailingDropZone(axis: .vertical, placement: .saved, space: space, model: model, length: 20)
                        .overlay { sidebarSeparator }
                }
                newTabRow
                Group {
                    ForEach(cached.filteredCurrentItems) { item in
                        sidebarItemView(item, space: space, selectedTabID: selectedTabID, splitCardIDs: splitCardIDs)
                    }
                }
                .animation(rowMotion, value: cached.currentFingerprint)
                OrbitTabTrailingDropZone(axis: .vertical, placement: .current, space: space, model: model, length: 40)
                let agents = model.agentTabGroups(in: space, ask: ohm?.intelligence?.ask)
                if !agents.isEmpty { OrbitAgentTabsSection(groups: agents, space: space, model: model) }
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: { width in
                if listWidth != width { listWidth = width }
            }
            .padding(.horizontal, 8)
        }
    }

    @ViewBuilder
    private func sidebarItemView(
        _ item: FlattenedSidebarItem, space: SpaceModel, selectedTabID: UUID?, splitCardIDs: Set<UUID>
    ) -> some View {
        let indent = CGFloat(item.depth) * OrbitSidebarMetrics.folderIndent
        let itemRowWidth = listWidth.map { max(0, $0 - indent) }
        Group {
            if item.row.kind == .folder, let folder = space.folders.model(item.row.id) {
                OrbitSidebarFolderRow(folder: folder, space: space, model: model)
            } else if item.row.kind == .split {
                let members = item.row.members.compactMap { space.shownTab($0) }
                if !members.isEmpty {
                    OrbitInlineSplitTabRowView(
                        members: members, space: space, model: model, layoutMode: .sidebar,
                        selectedTabID: selectedTabID, rowWidth: itemRowWidth)
                }
            } else if let tab = space.shownTab(item.row.id) {
                OrbitTabRowView(
                    tab: tab, space: space, model: model, layoutMode: .sidebar, isActive: tab.id == selectedTabID,
                    isPartOfActiveSplit: splitCardIDs.contains(tab.id), rowWidth: itemRowWidth)
            }
        }
        .padding(.leading, indent)
        .transaction(value: selectedTabID) { $0.animation = nil }
        .transition(.sidebarRow)
    }

    private var sidebarSeparator: some View {
        Rectangle().fill(Color(nsColor: .separatorColor).opacity(0.6)).frame(height: 0.5)
            .padding(.horizontal, OrbitSidebarMetrics.rowInset).allowsHitTesting(false).accessibilityHidden(true)
    }

    private func favoritesGrid(pins: [TabStateModel], in space: SpaceModel, selectedTabID: UUID?) -> some View {
        let columnCount = pins.count <= 2 ? 2 : min(4, pins.count)
        let columns = Self.favoriteColumns[columnCount] ?? Self.favoriteColumns[2]!
        let tileRadius = columnCount == 2 ? OrbitTokens.floatCornerRadius : OrbitTokens.favoriteTileRadius
        let isDragging = OrbitTabDragTracker.shared.isDragging
        return HStack(spacing: isDragging ? 4 : 0) {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(pins) { tab in
                    OrbitFavoriteTile(
                        height: 44, cornerRadius: tileRadius, tab: tab, space: space, model: model,
                        isActive: tab.id == selectedTabID)
                }
            }
            if isDragging {
                OrbitTabTrailingDropZone(axis: .horizontal, placement: .pinned, space: space, model: model, length: 14)
                    .frame(height: 44)
            }
        }
    }

    private var newTabRow: some View {
        Menu {
            Group { BrowserClosedTabsMenuItems(model: model) }.labelStyle(.titleAndIcon)
        } label: {
            HStack(spacing: OrbitSidebarMetrics.iconSpacing) {
                Image(systemName: "plus")
                    .frame(width: OrbitSidebarMetrics.iconSize, height: OrbitSidebarMetrics.iconSize)
                Text("New Tab")
            }
            .font(OrbitSidebarMetrics.titleFont).padding(.horizontal, OrbitSidebarMetrics.rowInset)
            .frame(maxWidth: .infinity, minHeight: OrbitSidebarMetrics.rowHeight, alignment: .leading)
            .contentShape(Rectangle())
        } primaryAction: {
            model.openNewTab()
        }
        .menuStyle(.button).menuIndicator(.hidden)
        .buttonStyle(SidebarActionStyle()).foregroundStyle(.secondary)
        .contextMenu { Group { BrowserClosedTabsMenuItems(model: model) }.labelStyle(.titleAndIcon) }
        .accessibilityIdentifier("orbit-sidebar-new-tab")
    }
}

/// A Space's tabs, which are where they were scrolled to when they come back from its agents.
private struct SidebarTabsScroll<Content: View>: View {
    let spaceID: UUID
    let cache: SidebarRowCache
    let content: Content
    @State private var position: ScrollPosition

    init(spaceID: UUID, cache: SidebarRowCache, @ViewBuilder content: () -> Content) {
        self.spaceID = spaceID
        self.cache = cache
        self.content = content()
        _position = State(initialValue: ScrollPosition(y: cache.offsets[spaceID] ?? 0))
    }

    var body: some View {
        ScrollView { content }
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.contentOffset.y
            } action: { _, offset in
                cache.offsets[spaceID] = offset
            }
    }
}

/// Reads `paletteController.isPresented` in isolation so palette changes never re-evaluate `OrbitSidebarView`.
private struct OrbitSpacePagerScrollLock: ViewModifier {
    let paletteController: OrbitCommandPaletteController?
    func body(content: Content) -> some View { content.scrollDisabled(paletteController?.isPresented == true) }
}

/// The address field's recessed capsule, quieter than the selected tab below it.
private struct SidebarFieldSurface: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    func body(content: Content) -> some View {
        let shape = Capsule()
        content.padding(.horizontal, 4)
            .frame(minHeight: OrbitSidebarMetrics.fieldHeight)
            .background(
                isHovered ? OrbitTokens.fieldHover(for: colorScheme) : OrbitTokens.fieldFill(for: colorScheme),
                in: shape
            )
            .overlay {
                shape
                    .strokeBorder(OrbitTokens.fieldLine(for: colorScheme), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .clipShape(shape)
            .contentShape(shape)
            .onHover { hovering in
                withAnimation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)) {
                    isHovered = hovering
                }
            }
    }
}

// MARK: - Action Style & Space Indicators

struct SidebarActionStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                if configuration.isPressed {
                    OrbitSidebarMetrics.rowShape.fill(.primary.opacity(0.12))
                } else {
                    OrbitRowGround(state: hovered ? .hovered : .idle, radius: OrbitSidebarMetrics.rowRadius)
                }
            }
            .onHover { hovering in
                withAnimation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)) {
                    hovered = hovering
                }
            }
    }
}

struct SidebarSpaceIndicators: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.layoutDirection) private var layoutDirection
    let model: BrowserRootModel

    var body: some View {
        let spaces = visibleSpaces(in: model.browser)
        if spaces.count > 1 {
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(spaces) { space in
                            let selected = model.browser.shownSpace?.id == space.id
                            Button {
                                model.commandActions(windows: nil, layoutDirection: layoutDirection)
                                    .selectSpace(space.id)
                            } label: {
                                Circle()
                                    .fill(
                                        selected
                                            ? (colorScheme == .dark ? Color.white : .black) : .gray.opacity(0.6)
                                    )
                                    .frame(width: 6, height: 6).frame(width: 16, height: 24).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).help(space.settings.name).accessibilityLabel(space.settings.name)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
                .defaultScrollAnchor(.center, for: .alignment).scrollIndicators(.hidden)
                .frame(maxWidth: CGFloat(spaces.count) * 16).frame(height: 24)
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
    var cornerRadius: CGFloat = OrbitTokens.favoriteTileRadius
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let isActive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false
    @State private var dropEdge: OrbitTabDropEdge?
    @State private var tileWidth: CGFloat = 60

    private var isLoading: Bool {
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        return model.pages.residentPage(matching: assignment)?.showsLoading == true
    }

    // MARK: - Body

    var body: some View {
        let title = tab.shownTitle(in: model.browser.core.state)
        let dragItem = BrowserTabDragItem(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        Button {
            model.browser.selectTab(tab.id)
            model.pages.select()
        } label: {
            OrbitTabFaviconView(
                tab: tab, favicons: model.browser.core.state.favicons, size: OrbitSidebarMetrics.iconSize,
                cornerRadius: 4, isLoading: isLoading
            )
            .orbitSidebarFavoriteTileChrome(
                cornerRadius: cornerRadius, height: height,
                fill: isActive ? .clear : .primary.opacity(isHovered ? 0.1 : 0.06),
                activeRim: isActive ? nil : OrbitTokens.fieldLine(for: colorScheme)
            )
            .background { OrbitRowGround(state: isActive ? .selected : .idle, radius: cornerRadius) }
        }
        .buttonStyle(OrbitFavoriteTileButtonStyle(pressedScale: 0.97))
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            if tileWidth != $0 { tileWidth = $0 }
        }
        .onHover { hovering in withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) { isHovered = hovering } }
        .draggable(OrbitTabDragTracker.shared.beginDrag(dragItem))
        .orbitTabReorderDrop(
            axis: .horizontal, edge: $dropEdge, gap: 4, reduceMotion: reduceMotion,
            resolveEdge: { $0.x < tileWidth / 2 ? .before : .after },
            canAccept: { !model.spaceAccess.isLocked(space) && $0.tabID != tab.id },
            onDropItem: { item, edge in
                guard !model.spaceAccess.isLocked(space), item.tabID != tab.id else { return false }
                let pins = space.shownPins.filter { $0.id != item.tabID }
                guard let index = pins.firstIndex(where: { $0.id == tab.id }) else { return false }
                let before = edge == .before ? tab.id : pins.dropFirst(index + 1).first?.id
                return model.browser.moveTab(
                    item, to: .pinned, before: before, matching: BrowserSpaceRuntimeAssignment(space: space))
            }
        )
        .contextMenu { OrbitTabContextMenuContent(tab: tab, space: space, model: model) }
        .help(title).accessibilityLabel(title).accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

// MARK: - Flattened Folder Row

extension AnyTransition {
    /// A row leaves at once and shows once parted rows clear its place so titles never overlap.
    fileprivate static var sidebarRow: AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.12).delay(0.08)),
            removal: .opacity.animation(.linear(duration: 0.03)))
    }
}

private struct OrbitSidebarFolderRow: View {
    // MARK: - Variables

    let folder: FolderStateModel
    let space: SpaceModel
    let model: BrowserRootModel

    @Environment(\.self) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isRenaming = false
    @State private var renameDraft = ""
    @State private var isHovered = false
    @State private var dropZone: OrbitFolderDropZone?
    @FocusState private var isRenameFocused: Bool

    private var isSpaceLocked: Bool { model.spaceAccess.isLocked(space) }
    private var spaceAssignment: BrowserSpaceRuntimeAssignment { BrowserSpaceRuntimeAssignment(space: space) }
    private var folderLocation: BrowserFolderLocation { folder.location == .saved ? .saved : .current }
    private var childRows: [SidebarRow] { space.sidebar.inside(folder.id).rows }
    private var canAddNestedFolder: Bool {
        !isSpaceLocked && !folder.isGroup && model.browser.canAddFolder(inside: folder.id, matching: spaceAssignment)
    }

    private var insertionEdge: OrbitTabDropEdge? {
        switch dropZone {
        case .before: .before
        case .after: .after
        case .into, nil: nil
        }
    }

    // MARK: - Body

    var body: some View {
        Group {
            if isRenaming {
                renameFieldRow
            } else {
                Button(action: toggleExpanded) {
                    HStack(spacing: OrbitSidebarMetrics.iconSpacing) {
                        folderIcon
                        Text(verbatim: folder.title)
                            .font(OrbitSidebarMetrics.folderTitleFont)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(folder.isCollapsed ? 0 : 90))
                            .opacity(isHovered ? 0.9 : 0.55)
                            .animation(
                                OhmMotion.resolved(OrbitTokens.disclosureSpring, reduceMotion: reduceMotion),
                                value: folder.isCollapsed)
                    }
                    .padding(.horizontal, OrbitSidebarMetrics.rowInset)
                    .frame(height: OrbitSidebarMetrics.rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SidebarActionStyle())
                .onHover { hovering in
                    withAnimation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)) {
                        isHovered = hovering
                    }
                }
                .background {
                    if dropZone == .into {
                        OrbitSidebarMetrics.rowShape.fill(Color.accentColor.opacity(0.14))
                            .overlay {
                                OrbitSidebarMetrics.rowShape
                                    .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1)
                            }
                            .allowsHitTesting(false)
                    }
                }
                .modifier(OrbitTabInsertionLine(axis: .vertical, edge: insertionEdge))
                .orbitTabDrop(
                    zone: $dropZone, reduceMotion: reduceMotion,
                    resolveZone: { location in
                        let height = OrbitSidebarMetrics.rowHeight
                        if location.y < height * 0.25 { return .before }
                        if location.y > height * 0.75 { return .after }
                        return .into
                    },
                    canAccept: { _ in !isSpaceLocked },
                    onDropItem: { item, zone in commitDrop(of: item, zone: zone) }
                )
                .task(id: dropZone) {
                    guard dropZone == .into, folder.isCollapsed, !isSpaceLocked else { return }
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled, dropZone == .into, folder.isCollapsed, !isSpaceLocked else { return }
                    setExpanded(true)
                }
                .accessibilityValue(folder.isCollapsed ? "Collapsed" : "Expanded")
                .contextMenu { folderContextMenu }
            }
        }
        .onChange(of: isSpaceLocked) { _, locked in
            if locked {
                cancelRename()
                dropZone = nil
            }
        }
        .onDisappear(perform: cancelRename)
    }

    // MARK: - Actions - Drop Ordering

    @MainActor
    private func commitDrop(of item: BrowserTabDragItem, zone: OrbitFolderDropZone) -> Bool {
        guard !isSpaceLocked else { return false }
        if zone == .into {
            if item.spaceAssignment == spaceAssignment {
                return model.browser.fileTabs(
                    [item.tabID], matching: spaceAssignment, into: folder.id, location: folderLocation)
            }
            return model.browser.moveTab(
                item, to: folder.location, folderID: folder.id, before: nil, matching: spaceAssignment)
        }
        if item.spaceAssignment != spaceAssignment {
            guard
                model.browser.moveTab(
                    item, to: folder.location, folderID: folder.parentID, before: nil, matching: spaceAssignment)
            else { return false }
        }
        if zone == .before {
            return model.browser.fileTabs(
                [item.tabID], matching: spaceAssignment, into: folder.parentID,
                location: folderLocation, before: nil, beforeFolderID: folder.id)
        }
        let rows = (folder.parentID.map(space.sidebar.inside) ?? space.sidebar.section(folder.location)).rows
        let next = rows.firstIndex(where: { $0.id == folder.id }).flatMap { index in
            rows[(index + 1)...].first {
                $0.kind.opensList || ($0.id != item.tabID && !$0.members.contains(item.tabID))
            }
        }
        let beforeTab = next.flatMap { $0.kind.opensList ? nil : ($0.members.first ?? $0.id) }
        let beforeFolder = next.flatMap { $0.kind.opensList ? $0.id : nil }
        return model.browser.fileTabs(
            [item.tabID], matching: spaceAssignment, into: folder.parentID,
            location: folderLocation, before: beforeTab, beforeFolderID: beforeFolder)
    }

    // MARK: - Actions - Subviews & Menus

    private var folderIcon: some View {
        let symbol = folder.symbol.flatMap { $0.isEmpty ? nil : $0 } ?? "folder.fill"
        return Image(systemName: symbol)
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(folder.tint(in: space, environment))
            .frame(width: OrbitSidebarMetrics.iconSize, height: OrbitSidebarMetrics.iconSize)
    }

    private var renameFieldRow: some View {
        HStack(spacing: OrbitSidebarMetrics.iconSpacing) {
            folderIcon
            TextField("Folder Name", text: $renameDraft)
                .textFieldStyle(.roundedBorder).controlSize(.small)
                .focused($isRenameFocused).defaultFocus($isRenameFocused, true).onAppear { isRenameFocused = true }
                .onSubmit(commitRename).onExitCommand(perform: cancelRename)
                .onChange(of: isRenameFocused) { _, focused in if !focused && isRenaming { commitRename() } }
        }
        .font(OrbitSidebarMetrics.folderTitleFont)
        .padding(.horizontal, OrbitSidebarMetrics.rowInset).frame(height: OrbitSidebarMetrics.rowHeight)
    }

    @ViewBuilder
    private var folderContextMenu: some View {
        if !isSpaceLocked {
            Group {
                Button("Rename", systemImage: "pencil", action: beginRename)
                if canAddNestedFolder {
                    item("New Nested Folder", symbol: "folder.badge.plus") {
                        let added = model.browser.addFolder(parentID: folder.id, matching: spaceAssignment)
                        if added != nil, folder.isCollapsed { setExpanded(true) }
                    }
                }
                item(
                    folder.isCollapsed ? "Expand" : "Collapse",
                    symbol: folder.isCollapsed ? "chevron.right" : "chevron.down", action: toggleExpanded)
                Divider()
                if folder.isGroup {
                    item("Ungroup", symbol: FolderMenuAction.ungroup.symbol, action: deleteFolder)
                } else {
                    item(
                        "Delete Folder", symbol: childRows.isEmpty ? "trash" : "folder.badge.minus",
                        role: childRows.isEmpty ? .destructive : nil, action: deleteFolder)
                    if hasDescendantTab(in: folder.id) {
                        item(
                            "Delete Folder and Tabs", symbol: "trash", role: .destructive, action: deleteFolderAndTabs)
                    }
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    private func item(
        _ title: LocalizedStringKey, symbol: String, role: ButtonRole? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(title, systemImage: symbol, role: role) { if !isSpaceLocked { action() } }
    }

    // MARK: - Actions - Mutations

    private func toggleExpanded() { setExpanded(folder.isCollapsed) }

    private func setExpanded(_ expanded: Bool) {
        guard !isSpaceLocked else { return }
        withAnimation(reduceMotion ? nil : OrbitTokens.disclosureSpring) {
            _ = model.browser.setFolderCollapsed(folder.id, in: space.id, isCollapsed: !expanded)
        }
    }

    private func deleteFolder() {
        let title = folder.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let isGroup = folder.isGroup
        guard model.browser.deleteFolder(folder.id, matching: spaceAssignment) else { return }
        let message: String
        if isGroup {
            message =
                title.isEmpty
                ? String(localized: "Folder Ungrouped") : String(localized: "Ungrouped “\(title)”")
        } else {
            message =
                title.isEmpty ? String(localized: "Folder Deleted") : String(localized: "Deleted “\(title)”")
        }
        model.chrome.showNotice(
            BrowserNotice(
                message: message, systemImage: isGroup ? FolderMenuAction.ungroup.symbol : "folder.badge.minus")
        )
    }

    private func deleteFolderAndTabs() {
        guard model.browser.deleteFolderAndContents(folder.id, matching: spaceAssignment) else { return }
        model.pages.reconcile()
        model.pages.select()
    }

    private func hasDescendantTab(in folderID: UUID) -> Bool {
        var visited: Set<UUID> = []
        var stack: [UUID] = [folderID]
        while let current = stack.popLast() {
            guard visited.insert(current).inserted else { continue }
            for row in space.sidebar.inside(current).rows {
                if row.kind == .folder {
                    stack.append(row.id)
                } else if row.kind != .split || !row.members.isEmpty {
                    return true
                }
            }
        }
        return false
    }

    private func beginRename() {
        guard !isSpaceLocked, !isRenaming else { return }
        (renameDraft, isRenaming) = (folder.title, true)
    }

    private func commitRename() {
        guard isRenaming else { return }
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        (isRenaming, isRenameFocused) = (false, false)
        guard !isSpaceLocked, !trimmed.isEmpty, trimmed != folder.title else { return }
        _ = model.browser.renameFolder(folder.id, matching: spaceAssignment, title: trimmed)
    }

    private func cancelRename() {
        guard isRenaming else { return }
        (isRenaming, isRenameFocused, renameDraft) = (false, false, folder.title)
    }
}
