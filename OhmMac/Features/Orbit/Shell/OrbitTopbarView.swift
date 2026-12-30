import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class TopbarStructureCache {
    struct FolderSnapshot {
        let id: UUID
        let rows: [SidebarRow]
    }

    struct StructuralEntry {
        let spaceID: UUID
        let currentRows: [SidebarRow]
        let folders: [FolderSnapshot]
        let missingCardIDs: [UUID]
        let entries: [OrbitTabStripModel.Entry]
        let entryIDs: [UUID]
        let entryMemberCounts: [Int]
        let entryIDByTabID: [UUID: UUID]
        let entryIndexByID: [UUID: Int]
        let extraSplitSlots: Int
    }

    struct WidthCache {
        let entryMemberCounts: [Int]
        let visibleWidth: CGFloat
        let minimumWidth: CGFloat
        let splitMemberMinimumWidth: CGFloat
        let heldCount: Int?
        let extraWidth: CGFloat
        let selectedIndex: Int?
        let widths: [CGFloat]
        let contentWidth: CGFloat
    }

    private var structure: StructuralEntry?
    private var widthCache: WidthCache?
    /// Tracked outside SwiftUI state so scrolling the strip never triggers body re-evaluation.
    var scrollOffsetX: CGFloat = 0

    func structuralEntry(
        in space: SpaceModel, shownCards: [TabStateModel], isAgentTabSelected: Bool
    ) -> StructuralEntry {
        let currentRows = space.sidebar.section(.current).rows
        let missingCardIDs =
            isAgentTabSelected
            ? []
            : shownCards.compactMap { $0.placement != .pinned ? $0.id : nil }
        if let cached = structure,
            cached.spaceID == space.id,
            cached.currentRows == currentRows,
            cached.missingCardIDs == missingCardIDs,
            Self.foldersMatch(cached.folders, in: space)
        {
            return cached
        }
        var ordered: [OrbitTabStripModel.Entry] = []
        var seen: Set<UUID> = []
        var visitedFolders: Set<UUID> = []
        var folders: [FolderSnapshot] = []
        func appendRows(_ rows: [SidebarRow]) {
            for row in rows {
                if row.kind == .folder {
                    guard visitedFolders.insert(row.id).inserted else { continue }
                    let childRows = space.sidebar.inside(row.id).rows
                    folders.append(FolderSnapshot(id: row.id, rows: childRows))
                    appendRows(childRows)
                } else if row.kind == .split {
                    let tabs = row.members.compactMap(space.shownTab).filter { seen.insert($0.id).inserted }
                    if let first = tabs.first {
                        ordered.append(OrbitTabStripModel.Entry(id: tabs.count > 1 ? row.id : first.id, tabs: tabs))
                    }
                } else if seen.insert(row.id).inserted, let tab = space.shownTab(row.id) {
                    ordered.append(OrbitTabStripModel.Entry(id: tab.id, tabs: [tab]))
                }
            }
        }
        appendRows(currentRows)
        if !isAgentTabSelected {
            let missing = shownCards.filter { $0.placement != .pinned && seen.insert($0.id).inserted }
            if missing.count > 1, let groupID = missing.first?.splitGroupID,
                missing.allSatisfy({ $0.splitGroupID == groupID })
            {
                ordered.insert(OrbitTabStripModel.Entry(id: groupID, tabs: missing), at: 0)
            } else {
                for shown in missing.reversed() {
                    ordered.insert(
                        OrbitTabStripModel.Entry(id: shown.id, tabs: [shown]),
                        at: shown.placement == .saved ? 0 : ordered.endIndex)
                }
            }
        }
        var entryIDByTabID: [UUID: UUID] = [:]
        var entryIndexByID: [UUID: Int] = [:]
        entryIndexByID.reserveCapacity(ordered.count)
        var extraSplitSlots = 0
        for (index, entry) in ordered.enumerated() {
            entryIndexByID[entry.id] = index
            extraSplitSlots += max(0, entry.tabs.count - 1)
            for tab in entry.tabs { entryIDByTabID[tab.id] = entry.id }
        }
        let built = StructuralEntry(
            spaceID: space.id, currentRows: currentRows, folders: folders, missingCardIDs: missingCardIDs,
            entries: ordered, entryIDs: ordered.map(\.id), entryMemberCounts: ordered.map { $0.tabs.count },
            entryIDByTabID: entryIDByTabID, entryIndexByID: entryIndexByID, extraSplitSlots: extraSplitSlots)
        structure = built
        return built
    }

    func resolvedWidths(
        entryMemberCounts: [Int], visibleWidth: CGFloat, minimumWidth: CGFloat,
        splitMemberMinimumWidth: CGFloat, heldCount: Int?, extraWidth: CGFloat, selectedIndex: Int?
    ) -> (widths: [CGFloat], contentWidth: CGFloat) {
        if let cached = widthCache,
            cached.entryMemberCounts == entryMemberCounts,
            cached.visibleWidth == visibleWidth,
            cached.minimumWidth == minimumWidth,
            cached.splitMemberMinimumWidth == splitMemberMinimumWidth,
            cached.heldCount == heldCount,
            cached.extraWidth == extraWidth,
            cached.selectedIndex == selectedIndex
        {
            return (cached.widths, cached.contentWidth)
        }
        let widths = OrbitTabStripLayout.itemWidths(
            entryMemberCounts: entryMemberCounts, availableWidth: visibleWidth, minimumWidth: minimumWidth,
            splitMemberMinimumWidth: splitMemberMinimumWidth, heldCount: heldCount, extraWidth: extraWidth,
            selectedIndex: selectedIndex)
        let contentWidth =
            widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * OrbitTabStripLayout.spacing
        widthCache = WidthCache(
            entryMemberCounts: entryMemberCounts, visibleWidth: visibleWidth, minimumWidth: minimumWidth,
            splitMemberMinimumWidth: splitMemberMinimumWidth, heldCount: heldCount, extraWidth: extraWidth,
            selectedIndex: selectedIndex, widths: widths, contentWidth: contentWidth)
        return (widths, contentWidth)
    }

    private static func foldersMatch(_ snapshots: [FolderSnapshot], in space: SpaceModel) -> Bool {
        for snapshot in snapshots where space.sidebar.inside(snapshot.id).rows != snapshot.rows {
            return false
        }
        return true
    }
}

/// Unified value model of the horizontal tab strip's pins, recursively flattened current entries, agents, and selection.
@MainActor
private struct OrbitTabStripModel {
    // MARK: - Types

    struct Entry: Identifiable {
        let id: UUID
        let tabs: [TabStateModel]
    }

    struct StructuralIdentity: Equatable {
        let entryIDs: [UUID]
        let pinIDs: [UUID]
        let hasAgents: Bool
        let selectedKey: UUID?
        let heldCount: Int?
    }

    // MARK: - Variables

    let space: SpaceModel
    let pins: [TabStateModel]
    let entries: [Entry]
    let entryIDs: [UUID]
    let entryMemberCounts: [Int]
    let entryIDByTabID: [UUID: UUID]
    let entryIndexByID: [UUID: Int]
    let extraSplitSlots: Int
    let agents: [OrbitAgentTabGroup]
    let selectedID: UUID?
    let isAgentTabSelected: Bool

    var needsStrip: Bool {
        if !pins.isEmpty { return true }
        if entries.count > 1 { return true }
        if let first = entries.first, first.tabs.count > 1 { return true }
        return !agents.isEmpty && !entries.isEmpty
    }

    // MARK: - Initializers

    static func make(
        in model: BrowserRootModel, ask: AskSessionStore?, cache: TopbarStructureCache
    ) -> OrbitTabStripModel? {
        guard let space = model.browser.shownSpace, !model.spaceAccess.isLocked(space) else { return nil }
        let pins = space.shownPins
        let shownTab = model.browser.shownTab
        let shownCards = model.browser.shownCards
        let selectedID = shownTab?.id
        let isAgentSelected = shownCards.count == 1 && shownTab?.placement == .agent
        let structure = cache.structuralEntry(
            in: space, shownCards: shownCards, isAgentTabSelected: isAgentSelected)
        let agents = model.agentTabGroups(in: space, ask: ask)
        return OrbitTabStripModel(
            space: space, pins: pins, entries: structure.entries, entryIDs: structure.entryIDs,
            entryMemberCounts: structure.entryMemberCounts, entryIDByTabID: structure.entryIDByTabID,
            entryIndexByID: structure.entryIndexByID, extraSplitSlots: structure.extraSplitSlots,
            agents: agents, selectedID: selectedID, isAgentTabSelected: isAgentSelected)
    }

    // MARK: - Actions - Queries

    func entryID(for tabID: UUID?) -> UUID? {
        tabID.flatMap { entryIDByTabID[$0] }
    }

    func structuralIdentity(compact: Bool, heldCount: Int?) -> StructuralIdentity {
        let showsSelection = compact && (entries.count + (pins.isEmpty ? 0 : 1) + (agents.isEmpty ? 0 : 1) > 1)
        return StructuralIdentity(
            entryIDs: entryIDs, pinIDs: pins.map(\.id), hasAgents: !agents.isEmpty,
            selectedKey: showsSelection ? selectedID : nil, heldCount: heldCount)
    }
}

/// Places horizontal strip subviews using pre-resolved widths computed once per input change.
private struct OrbitTabStripLayout: Layout {
    // MARK: - Static Variables

    static let spacing: CGFloat = 1

    // MARK: - Variables

    let widths: [CGFloat]
    let minimumWidth: CGFloat
    let height: CGFloat

    // MARK: - Actions - Sizing

    static func itemWidths(
        entryMemberCounts: [Int], availableWidth: CGFloat, minimumWidth: CGFloat, splitMemberMinimumWidth: CGFloat,
        heldCount: Int?, extraWidth: CGFloat, selectedIndex: Int?
    ) -> [CGFloat] {
        let count = entryMemberCounts.count
        guard count > 0 else { return [] }
        let minimumWidths = entryMemberCounts.enumerated().map { index, members in
            let entryMin =
                members > 1
                ? max(minimumWidth, CGFloat(members) * splitMemberMinimumWidth + CGFloat(members - 1))
                : minimumWidth
            return entryMin + (index == selectedIndex ? extraWidth : 0)
        }
        let denominator = CGFloat(max(1, count, heldCount ?? 0))
        let totalSpacing = CGFloat(max(0, count - 1)) * spacing
        let appliedExtra = selectedIndex != nil ? extraWidth : 0
        let base = max(minimumWidth, (availableWidth - totalSpacing - appliedExtra) / denominator)
        var widths = zip(0..<count, minimumWidths).map { index, minWidth in
            max(minWidth, base + (index == selectedIndex ? appliedExtra : 0))
        }
        // When a split entry claims more than `base`, reclaim slack from flexible siblings so tabs fit without
        // overlapping or scrolling prematurely.
        let excess = widths.reduce(0, +) + totalSpacing - availableWidth
        if excess > 0 {
            let slack = zip(widths, minimumWidths).map { max(0, $0 - $1) }
            let totalSlack = slack.reduce(0, +)
            if totalSlack > 0 {
                let ratio = min(1, excess / totalSlack)
                for index in widths.indices {
                    widths[index] -= slack[index] * ratio
                }
            }
        }
        return widths
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let totalWidth = widths.reduce(0, +) + CGFloat(max(0, subviews.count - 1)) * Self.spacing
        return CGSize(width: totalWidth, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (index, subview) in subviews.enumerated() {
            let width = index < widths.count ? widths[index] : minimumWidth
            subview.place(
                at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + Self.spacing
        }
    }
}

/// Compact tabs share the toolbar with the location field. Separate tabs fill the row below.
struct OrbitTopbarView: View {
    // MARK: - Static Variables

    /// Leaving tab vanishes at once since the address already shows the next selection; ground fades.
    private static let swap = AnyTransition.asymmetric(
        insertion: .opacity, removal: .opacity.animation(.linear(duration: 0.01)))
    private static var openPill: some View {
        OrbitSelectedTabPill().frame(height: OrbitSidebarMetrics.rowHeight).transition(.opacity)
    }

    // MARK: - Variables

    let model: BrowserRootModel
    let compact: Bool
    var editor: OrbitCommandPaletteOverlay?
    /// Where the page is in the window, for a strip in the toolbar to center on.
    var page: ClosedRange<CGFloat> = 0...0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @State private var isPointerInside = false
    /// Preserves tab widths while closing under the pointer so the next close button lands under it.
    @State private var heldCount: Int?
    @State private var hasAppeared = false
    @State private var structureCache = TopbarStructureCache()

    private var motion: Animation? { OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion) }
    var supportsInlineEditing: Bool { Self.supportsInlineEditing(in: model) }
    var needsStrip: Bool { Self.needsStrip(in: model) }

    // MARK: - Actions - Strip Queries

    static func supportsInlineEditing(in model: BrowserRootModel) -> Bool {
        guard let space = model.browser.shownSpace, !model.spaceAccess.isLocked(space) else { return false }
        if let tab = model.browser.shownTab, tab.placement == .pinned {
            return space.shownPins.contains { $0.id == tab.id }
        }
        return model.browser.shownCards.count <= 1
    }

    static func usesCompactToolbar(in model: BrowserRootModel, layout: BrowserTabLayout) -> Bool {
        layout.inline && supportsInlineEditing(in: model)
    }

    static func showsSeparateStrip(in model: BrowserRootModel, layout: BrowserTabLayout) -> Bool {
        layout.hasSeparateStrip(supportsInlineEditing: supportsInlineEditing(in: model)) && needsStrip(in: model)
    }

    static func needsStrip(in model: BrowserRootModel) -> Bool {
        guard let space = model.browser.shownSpace, !model.spaceAccess.isLocked(space) else { return false }
        if !space.sidebar.section(.pinned).rows.isEmpty { return true }
        if model.browser.shownCards.count > 1 { return true }
        var count = 0
        var visitedFolders: Set<UUID> = []
        func hasMoreThanOne(_ rows: [SidebarRow]) -> Bool {
            for row in rows {
                if row.kind == .folder {
                    guard visitedFolders.insert(row.id).inserted else { continue }
                    if hasMoreThanOne(space.sidebar.inside(row.id).rows) { return true }
                } else if row.kind == .split {
                    return true
                } else {
                    count += 1
                    if count > 1 { return true }
                }
            }
            return false
        }
        if hasMoreThanOne(space.sidebar.section(.current).rows) { return true }
        if count == 1, space.tabs.models.contains(where: { $0.placement == .agent }) { return true }
        return false
    }

    // MARK: - Body

    var body: some View {
        if let stripModel = OrbitTabStripModel.make(
            in: model, ask: ohm?.intelligence?.ask, cache: structureCache)
        {
            let entryIDs = stripModel.entryIDs
            let stripHeight = compact ? 36 : OrbitTabTrack.height
            let showsSelectedInline =
                stripModel.selectedID != nil
                && (stripModel.entryID(for: stripModel.selectedID) != nil
                    || stripModel.pins.contains { $0.id == stripModel.selectedID }
                    || (stripModel.isAgentTabSelected && !stripModel.agents.isEmpty))
            let overlaysInlineEditor = compact && !showsSelectedInline && editor != nil
            GeometryReader { proxy in
                let room = proxy.frame(in: .global)
                let span =
                    compact
                    ? span(
                        entryCount: stripModel.entries.count, extraSplitSlots: stripModel.extraSplitSlots,
                        pins: stripModel.pins.count, hasAgents: !stripModel.agents.isEmpty, in: room.minX...room.maxX)
                    : room.minX...room.maxX
                let total = span.upperBound - span.lowerBound
                let lead = layoutDirection == .rightToLeft ? room.maxX - span.upperBound : span.lowerBound - room.minX
                ZStack {
                    strip(stripModel, width: total, showsSelectedInline: showsSelectedInline)
                        .opacity(overlaysInlineEditor ? 0 : 1)
                        .allowsHitTesting(!overlaysInlineEditor)
                    if overlaysInlineEditor, let editor {
                        editor.frame(height: 32)
                    }
                }
                .animation(nil, value: overlaysInlineEditor)
                .frame(width: total, height: stripHeight).clipShape(Capsule())
                .modifier(OrbitTabStripSurface(isShown: compact)).modifier(OrbitTabTrack(isShown: !compact))
                .padding(.leading, lead).frame(maxWidth: .infinity, alignment: .leading)
                .onHover { inside in
                    isPointerInside = inside
                    if !inside { heldCount = nil }
                }
                .onChange(of: entryIDs) { old, new in
                    let next = isPointerInside && new.count < old.count ? max(heldCount ?? 0, old.count) : nil
                    if heldCount != next { heldCount = next }
                }
                .animation(motion, value: stripModel.structuralIdentity(compact: compact, heldCount: heldCount))
            }
            .frame(height: stripHeight).padding(.horizontal, compact ? 0 : 8).padding(.bottom, compact ? 0 : 6)
        }
    }

    // MARK: - Actions - Strip

    private func span(
        entryCount: Int, extraSplitSlots: Int, pins: Int, hasAgents: Bool, in room: ClosedRange<CGFloat>
    ) -> ClosedRange<CGFloat> {
        let opensBeside = (pins > 0 || hasAgents) && entryCount > 0
        let count = CGFloat(max(1, entryCount, heldCount ?? 0) + extraSplitSlots + (opensBeside ? 1 : 0))
        let beside = CGFloat(pins) * 37 + (hasAgents ? OrbitAgentTabsButton.width : 0)
        return BrowserToolbarState.stripSpan(
            in: room, around: (page.lowerBound + page.upperBound) / 2,
            comfortable: beside + 420 + (count - 1) * 160, most: beside + count * 624)
    }

    private func strip(_ stripModel: OrbitTabStripModel, width total: CGFloat, showsSelectedInline: Bool) -> some View {
        let pins = stripModel.pins
        let entries = stripModel.entries
        let agents = stripModel.agents
        let selectedID = stripModel.selectedID
        let space = stripModel.space
        let slots = max(1, Int((total * 0.4) / 37))
        let visibleCount = pins.count > slots ? slots - 1 : pins.count
        let open = compact ? pins.firstIndex { $0.id == selectedID } : nil
        let visible = pins.prefix(visibleCount) + (open.map { $0 < visibleCount ? [] : [pins[$0]] } ?? [])
        let hasMenu = pins.count > visibleCount
        let room =
            total - CGFloat(visible.count + (hasMenu ? 1 : 0)) * 37
            - (agents.isEmpty ? 0 : OrbitAgentTabsButton.width)
        let isAgentOpen = compact && stripModel.isAgentTabSelected && !agents.isEmpty
        let opensInPlace = open != nil || isAgentOpen
        let hidesEmptyTabs = entries.isEmpty && opensInPlace
        let count = CGFloat(max(1, entries.count + (opensInPlace ? 1 : 0), heldCount ?? 0))
        let extra: CGFloat = compact && room / count < 260 ? 80 : 0
        let minimumWidth: CGFloat = compact ? 78 : 108
        let width = max(minimumWidth, (room - (hidesEmptyTabs ? 0 : 3) - extra) / count)
        let address = opensInPlace ? min(max(0, room - (hidesEmptyTabs ? 0 : 4)), width + extra) : 0
        return HStack(spacing: 0) {
            ForEach(visible) { pinnedTab($0, in: space, selectedID: selectedID, address: address).transition(.opacity) }
            if hasMenu { overflowMenu(of: pins.dropFirst(visibleCount), in: space, selectedID: selectedID) }
            if !hidesEmptyTabs {
                if compact, !showsSelectedInline, entries.isEmpty {
                    BrowserLocationButton(model: model, compact: true)
                        .frame(maxWidth: .infinity).frame(height: 32)
                } else {
                    tabs(
                        stripModel, available: room - address, total: total,
                        minimumWidth: minimumWidth - OrbitTabStripLayout.spacing,
                        extra: opensInPlace ? 0 : extra)
                }
            }
            if !agents.isEmpty {
                agentTabs(
                    agents, in: space, isAgentTabSelected: stripModel.isAgentTabSelected,
                    address: isAgentOpen ? address : 0
                )
                .transition(.opacity)
            }
        }
        .overlay(alignment: .leading) { if pins.isEmpty { OrbitFirstPinDropZone(space: space, model: model) } }
    }

    private func overflowMenu(
        of pins: ArraySlice<TabStateModel>, in space: SpaceModel, selectedID: UUID?
    ) -> some View {
        Menu {
            ForEach(pins) { pin in
                Button {
                    guard model.browser.shownSpace?.id == space.id, !model.spaceAccess.isLocked(space),
                        space.shownPins.contains(where: { $0.id == pin.id })
                    else { return }
                    model.browser.selectTab(pin.id)
                    model.pages.select()
                } label: {
                    Label(
                        pin.shownTitle(in: model.browser.core.state),
                        systemImage: pin.id == selectedID ? "checkmark" : "pin")
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Image(systemName: "chevron.right.2").frame(width: 34, height: 28)
                .background { if pins.contains(where: { $0.id == selectedID }) { OrbitSelectedTabPill() } }
        }
        .menuIndicator(.hidden).menuStyle(.button).buttonStyle(.plain)
        .accessibilityLabel("More Pinned Tabs").help("More Pinned Tabs").frame(width: 37)
    }

    private func pinnedTab(_ pin: TabStateModel, in space: SpaceModel, selectedID: UUID?, address: CGFloat) -> some View
    {
        let isOpen = compact && pin.id == selectedID
        let isEditing = isOpen && editor != nil
        return ZStack(alignment: .leading) {
            if isOpen {
                Self.openPill
                selectedTab(pin, in: space, width: address + 7).transition(Self.swap)
            }
            OrbitPinnedTab(
                tab: pin, space: space, model: model, selected: pin.id == selectedID, isOpen: isOpen
            )
            .allowsHitTesting(!isEditing).opacity(isEditing ? 0 : 1).accessibilityHidden(isEditing)
        }
        .frame(width: 37 + (isOpen ? address : 0), alignment: .leading).clipShape(Capsule()).geometryGroup()
    }

    private func agentTabs(
        _ groups: [OrbitAgentTabGroup], in space: SpaceModel, isAgentTabSelected: Bool, address: CGFloat
    ) -> some View {
        ZStack(alignment: .trailing) {
            if address > 0, let tab = model.browser.shownTab {
                Self.openPill.padding(.horizontal, 2)
                selectedTab(tab, in: space, width: address).frame(width: address)
                    .padding(.trailing, OrbitAgentTabsButton.width).transition(Self.swap)
            }
            OrbitAgentTabsButton(groups: groups, space: space, model: model)
                .background { if !compact && isAgentTabSelected { OrbitSelectedTabPill() } }
        }
        .frame(width: OrbitAgentTabsButton.width + address, alignment: .trailing).clipShape(Capsule()).geometryGroup()
    }

    private func tabs(
        _ stripModel: OrbitTabStripModel, available: CGFloat, total: CGFloat, minimumWidth: CGFloat, extra: CGFloat
    ) -> some View {
        let entries = stripModel.entries
        let selectedID = stripModel.selectedID
        let space = stripModel.space
        // A split's entry has an ID of its own, which none of its tabs has.
        let selectedEntryID = stripModel.entryID(for: selectedID)
        let selectedEntry = selectedEntryID.flatMap { stripModel.entryIndexByID[$0] }
        let selectedIndex = extra > 0 ? selectedEntry : nil
        let beforeSelection = selectedEntry.flatMap { $0 > 0 ? entries[$0 - 1].id : nil }
        let lastID = entries.last?.id
        let isAlone = entries.count == 1 && available == total
        let horizontalInset = min(2, max(0, available) / 2)
        let visibleWidth = max(0, available - horizontalInset * 2)
        let splitMemberMinimumWidth: CGFloat = 76
        let (widths, contentWidth) = structureCache.resolvedWidths(
            entryMemberCounts: stripModel.entryMemberCounts, visibleWidth: visibleWidth, minimumWidth: minimumWidth,
            splitMemberMinimumWidth: splitMemberMinimumWidth, heldCount: heldCount, extraWidth: extra,
            selectedIndex: selectedIndex)
        let overflows = contentWidth > visibleWidth + 1
        return ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                OrbitTabStripLayout(widths: widths, minimumWidth: minimumWidth, height: 36) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        let isSelected = entry.id == selectedEntryID
                        let entryWidth = widths[index]
                        content(of: entry, in: space, selectedID: selectedID, isAlone: isAlone, width: entryWidth)
                            .frame(width: entryWidth, height: 36)
                            .clipped()
                            .overlay(alignment: .trailing) {
                                if entry.id != lastID && !isSelected && entry.id != beforeSelection {
                                    Rectangle().fill(.separator).frame(width: 1, height: 16)
                                }
                            }
                            .geometryGroup().id(entry.id)
                            .transition(.opacity)
                    }
                }
                .overlay(alignment: .trailing) {
                    OrbitTabTrailingDropZone(
                        axis: .horizontal, placement: .current, space: space, model: model, length: 4)
                }
                .frame(height: 36)
            }
            .frame(width: visibleWidth)
            .clipped()
            .padding(.horizontal, horizontalInset)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.contentOffset.x
            } action: { _, offset in
                structureCache.scrollOffsetX = offset
            }
            .onAppear {
                if overflows, let id = selectedEntryID,
                    !isEntryVisible(
                        index: selectedEntry, widths: widths,
                        scrollOffsetX: structureCache.scrollOffsetX, visibleWidth: visibleWidth)
                {
                    scroll.scrollTo(id)
                }
                hasAppeared = true
            }
            .onChange(of: selectedID) { _, selected in
                guard overflows, let id = stripModel.entryID(for: selected),
                    let index = stripModel.entryIndexByID[id],
                    !isEntryVisible(
                        index: index, widths: widths,
                        scrollOffsetX: structureCache.scrollOffsetX, visibleWidth: visibleWidth)
                else { return }
                if hasAppeared {
                    withAnimation(motion) { scroll.scrollTo(id) }
                } else {
                    scroll.scrollTo(id)
                }
            }
            .onChange(of: visibleWidth) { _, width in
                guard contentWidth > width + 1, let id = selectedEntryID,
                    !isEntryVisible(
                        index: selectedEntry, widths: widths,
                        scrollOffsetX: structureCache.scrollOffsetX, visibleWidth: width)
                else { return }
                scroll.scrollTo(id)
            }
        }
    }

    private func isEntryVisible(
        index: Int?, widths: [CGFloat], scrollOffsetX: CGFloat, visibleWidth: CGFloat
    ) -> Bool {
        guard let index, widths.indices.contains(index) else { return true }
        let spacing = OrbitTabStripLayout.spacing
        var minX: CGFloat = 0
        for earlier in 0..<index { minX += widths[earlier] + spacing }
        let maxX = minX + widths[index]
        return minX >= scrollOffsetX - 0.5 && maxX <= scrollOffsetX + visibleWidth + 0.5
    }

    @ViewBuilder
    private func content(
        of entry: OrbitTabStripModel.Entry, in space: SpaceModel, selectedID: UUID?, isAlone: Bool, width: CGFloat
    ) -> some View {
        if entry.tabs.count > 1 {
            OrbitInlineSplitTabRowView(
                members: entry.tabs, space: space, model: model, layoutMode: .topbar, selectedTabID: selectedID,
                rowWidth: width)
        } else if let tab = entry.tabs.first {
            ZStack {
                if compact && tab.id == selectedID {
                    if !isAlone { Self.openPill }
                    selectedTab(tab, in: space, width: width).transition(Self.swap)
                } else {
                    OrbitTabRowView(
                        tab: tab, space: space, model: model, layoutMode: .topbar, isActive: tab.id == selectedID,
                        rowWidth: width
                    )
                    .transition(Self.swap)
                }
            }
        }
    }

    private func selectedTab(_ tab: TabStateModel, in space: SpaceModel, width: CGFloat) -> some View {
        ZStack {
            if let editor {
                editor
            } else {
                // A pin keeps its icon, a button of its own, before the address.
                OrbitCompactAddressPill(tab: tab, space: space, model: model)
                    .orbitTabRowDrop([tab], in: space, model: model, layoutMode: .topbar, width: width)
                    .padding(.leading, tab.placement == .pinned ? 30 : 0)
            }
        }
        .frame(height: 32).animation(nil, value: editor != nil)
    }
}

/// Where a dragged tab becomes the first pin. It is there only during a drag, as the first tab's close button lies
/// under it.
private struct OrbitFirstPinDropZone: View {
    let space: SpaceModel
    let model: BrowserRootModel

    var body: some View {
        if OrbitTabDragTracker.shared.isDragging {
            OrbitTabTrailingDropZone(axis: .horizontal, placement: .pinned, space: space, model: model, length: 12)
        }
    }
}

/// Owns hover state for the active compact tab pill so pointer movement never re-evaluates `OrbitTopbarView`.
private struct OrbitCompactAddressPill: View {
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let showsClose = tab.placement != .pinned && isHovered
        let dragItem = BrowserTabDragItem(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        HStack(spacing: 0) {
            BrowserLocationButton(
                model: model, compact: true, showsCloseButton: showsClose, followsPin: tab.placement == .pinned)
            if let audio = OrbitTabAudioButton(pages: model.pages, matching: assignment) {
                audio.padding(.trailing, 8)
            }
        }
        .draggable(OrbitTabDragTracker.shared.beginDrag(dragItem))
        .overlay(alignment: .leading) {
            if showsClose {
                BrowserTabCloseButton(tab: tab, space: space, model: model, height: OrbitSidebarMetrics.rowHeight)
                    .transition(.opacity)
            }
        }
        .onHover { hovering in
            withAnimation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)) {
                isHovered = hovering
            }
        }
        .contextMenu {
            Group {
                OrbitTabContextMenuContent(tab: tab, space: space, model: model, isInStrip: true)
                Divider()
                BrowserToolbarMenuItems()
            }
            .labelStyle(.titleAndIcon)
        }
        .orbitMiddleClick(isEnabled: tab.placement != .pinned) {
            OrbitTabActions.close(tab: tab, in: space, model: model)
        }
    }
}

/// The glass behind a strip in the toolbar, sizing directly with the tabs.
struct OrbitTabStripSurface: ViewModifier {
    let isShown: Bool
    /// Whether the glass answers a press, as a button's does.
    var isInteractive = false
    func body(content: Content) -> some View {
        if #available(macOS 26, *), isShown {
            content.orbitGlassSurface(in: Capsule(), interactive: isInteractive)
        } else {
            content
        }
    }
}

private struct OrbitTabTrack: ViewModifier {
    static let height: CGFloat = 32
    let isShown: Bool
    @Environment(\.colorScheme) private var colorScheme
    func body(content: Content) -> some View {
        if isShown {
            content.background { colorScheme == .dark ? Color.white.opacity(0.136) : Color.black.opacity(0.125) }
                .clipShape(Capsule())
        } else {
            content
        }
    }
}

struct OrbitSelectedTabPill: View {
    // MARK: - Static Variables

    static let darkHighlight = Color.white.opacity(0.12)
    static let darkSplitHighlight = Color.white.opacity(0.08)
    static let darkBorder = Color.white.opacity(0.16)
    static let lightHighlight = Color.white.opacity(0.72)
    static let lightBorder = Color.black.opacity(0.14)
    static let lightSplitHighlight = Color.white.opacity(0.5)
    static let lightSidebarSplitShade = Color.black.opacity(0.08)

    // MARK: - Variables

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        Capsule()
            .fill(isDark ? Self.darkHighlight : Self.lightHighlight)
            .overlay {
                Capsule()
                    .strokeBorder(isDark ? Self.darkBorder : Self.lightBorder, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
    }

    // MARK: - Actions - Elevation

    static func splitActiveFill(for colorScheme: ColorScheme, isTopbar: Bool) -> Color {
        if colorScheme == .dark { return darkSplitHighlight }
        return isTopbar ? lightSplitHighlight : lightSidebarSplitShade
    }
}

// MARK: - Reusable Downloads Button

struct OrbitDownloadsButton: View {
    let model: BrowserRootModel
    var arrowEdge: Edge = .bottom
    var alwaysShown = false

    private var unlockedSpace: SpaceModel? {
        model.browser.shownSpace.flatMap { model.spaceAccess.isLocked($0) ? nil : $0 }
    }
    var isShown: Bool {
        unlockedSpace != nil
            && (alwaysShown || !model.selectedUtilityDownloads.isEmpty || model.chrome.isDownloadsPresented)
    }

    private func canAccessDownloads(spaceID: UUID, profileID: UUID) -> Bool {
        model.browser.shownSpace.map {
            $0.id == spaceID && $0.profileID == profileID && !model.spaceAccess.isLocked($0)
        } ?? false
    }

    @ViewBuilder var popover: some View {
        if let space = unlockedSpace {
            OrbitDownloadsPopoverView(
                downloads: model.selectedUtilityDownloads, downloadCenter: model.pages.downloadCenter,
                profileID: space.profileID, previewDownload: model.chrome.previewDownload,
                canAccessFiles: { canAccessDownloads(spaceID: space.id, profileID: space.profileID) })
        }
    }

    var body: some View {
        if unlockedSpace != nil {
            let items = model.selectedUtilityDownloads
            if alwaysShown || !items.isEmpty || model.chrome.isDownloadsPresented {
                let isPresented = Binding(
                    get: { model.chrome.isDownloadsPresented && unlockedSpace != nil },
                    set: { model.chrome.isDownloadsPresented = $0 && unlockedSpace != nil })
                Button {
                    model.chrome.isDownloadsPresented = !model.chrome.isDownloadsPresented && unlockedSpace != nil
                } label: {
                    Label {
                        Text("Downloads")
                    } icon: {
                        OrbitDownloadsIcon(
                            isLive: items.contains { $0.phase.isLive },
                            completedCount: items.filter(\.phase.isComplete).count,
                            progress: items.notificationProgress)
                    }
                }
                .labelStyle(.iconOnly)
                .help("Downloads").ohmPopover(isPresented: isPresented, arrowEdge: arrowEdge) { popover }
            }
        }
    }
}

/// Safari's arrow in a circle. While something downloads the circle fills smoothly as it arrives, then settles with a
/// brief completion pulse when a download succeeds.
private struct OrbitDownloadsIcon: View {
    let isLive: Bool
    let completedCount: Int
    let progress: Double?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsDone = false
    @State private var completionGeneration = 0

    var body: some View {
        ZStack {
            if isLive {
                ZStack {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 8.5, weight: .semibold))
                    Circle().stroke(.quaternary, lineWidth: 1.5)
                    Circle().trim(from: 0, to: min(max(progress ?? 0, 0), 1))
                        .stroke(.primary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: progress)
                }
                .frame(width: 16, height: 16)
                .transition(.opacity)
            } else if showsDone {
                Image(systemName: "checkmark.circle")
                    .foregroundStyle(OhmStatusTone.success.color)
                    .symbolEffect(.bounce, options: .nonRepeating, value: completionGeneration)
                    .transition(.opacity)
            } else {
                Image(systemName: "arrow.down.circle")
                    .transition(.opacity)
            }
        }
        .animation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion), value: isLive)
        .animation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion), value: showsDone)
        .onChange(of: isLive) { _, nowLive in
            if nowLive { showsDone = false }
        }
        .onChange(of: completedCount) { oldCount, newCount in
            guard newCount > oldCount else { return }
            completionGeneration += 1
            showsDone = true
        }
        .task(id: completionGeneration) {
            guard showsDone else { return }
            try? await Task.sleep(for: .seconds(2.4))
            if !Task.isCancelled { showsDone = false }
        }
    }
}

// MARK: - Downloads Popover

/// The one filled symbol at the end of a row, as in Safari's Downloads popover.
struct PopoverRowButton: View {
    let title: LocalizedStringKey
    let symbol: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(.secondary).contentShape(Circle())
        }
        .accessibilityLabel(title).help(title)
    }
}

private struct OrbitDownloadsPopoverView: View {
    // MARK: - Static Variables

    private static let width: CGFloat = 340
    private static let headerHeight: CGFloat = 40
    private static let rowSpacing: CGFloat = 2
    /// Half of the seventh row stays in sight, so a longer list shows that it scrolls.
    private static let mostRows: CGFloat = 6.5

    // MARK: - Variables

    let downloads: [DownloadState]
    let downloadCenter: BrowserDownloadCenter
    let profileID: UUID
    let previewDownload: ((URL?) -> Void)?
    let canAccessFiles: () -> Bool
    @State private var cachedIcons: [String: NSImage] = [:]
    @State private var existingFilePaths: Set<String> = []

    /// The list's height, from its rows' own, since a lazy stack only estimates the rows it hasn't drawn.
    private var listHeight: CGFloat {
        let rows = min(CGFloat(downloads.count), Self.mostRows)
        return rows * OrbitDownloadRow.height + (rows.rounded(.up) - 1) * Self.rowSpacing + 2 * OrbitFlyout.inset
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Downloads").fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                Spacer()
                if downloads.contains(where: { !$0.phase.isLive }) {
                    Button("Clear", action: clear).controlSize(.small)
                }
            }
            .padding(.horizontal, OrbitFlyout.inset + OrbitDownloadRow.padding)
            .frame(height: Self.headerHeight)
            Divider()
            if downloads.isEmpty {
                ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle")
                    .controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 12)
                    // At its own height, or it gives up its symbol to keep to the height the last row had.
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    LazyVStack(spacing: Self.rowSpacing) {
                        ForEach(downloads) { item in
                            let path = item.destinationURL.flatMap { $0.isFileURL ? $0.path : nil }
                            OrbitDownloadRow(
                                item: item, downloadCenter: downloadCenter, canAccessFiles: canAccessFiles,
                                cachedIcon: path.flatMap { cachedIcons[$0] },
                                isKnownExisting: path.map { existingFilePaths.contains($0) } ?? false,
                                onProbeFile: probeFile, onQuickLook: { previewDownload?($0) })
                        }
                    }
                    .padding(OrbitFlyout.inset)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: listHeight)
            }
        }
        .font(.system(size: 13)).frame(width: Self.width)
        // The sidebar's own ink reaches the popover it opens, and would draw the line and Clear as dark as its symbols.
        .foregroundStyle(Color.primary)
        .onAppear { if canAccessFiles() { _ = downloadCenter.acknowledgeItems(for: profileID) } }
        .onChange(of: canAccessFiles()) { _, allowed in if !allowed { clearCaches(preview: true) } }
        .onChange(of: profileID) { clearCaches(preview: true) }
        .onDisappear { clearCaches() }
    }

    // MARK: - Actions

    private func clear() {
        guard canAccessFiles() else { return }
        for item in downloads where !item.phase.isLive { downloadCenter.clear(item.id) }
    }

    private func probeFile(at url: URL) {
        guard canAccessFiles(), url.isFileURL else { return }
        let path = url.path
        let needsIcon = cachedIcons[path] == nil
        Task {
            let result: (exists: Bool, icon: NSImage?) = await Task.detached(priority: .utility) {
                let exists = FileManager.default.fileExists(atPath: path)
                return (exists, exists && needsIcon ? NSWorkspace.shared.icon(forFile: path) : nil)
            }.value
            guard canAccessFiles() else { return }
            if result.exists {
                existingFilePaths.insert(path)
                if let icon = result.icon { cachedIcons[path] = icon }
            } else {
                existingFilePaths.remove(path)
                cachedIcons.removeValue(forKey: path)
            }
        }
    }

    private func clearCaches(preview: Bool = false) {
        cachedIcons.removeAll()
        existingFilePaths.removeAll()
        if preview { previewDownload?(nil) }
    }
}

private struct OrbitDownloadRow: View {
    // MARK: - Static Variables

    /// Every row's, with room for a name over two lines of why it stopped.
    static let height: CGFloat = 56
    static let padding: CGFloat = 12
    private static let actionSize: CGFloat = 24
    private static let typeIconCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 128
        return cache
    }()

    // MARK: - Variables

    let item: DownloadState
    let downloadCenter: BrowserDownloadCenter
    let canAccessFiles: () -> Bool
    let cachedIcon: NSImage?
    let isKnownExisting: Bool
    let onProbeFile: (URL) -> Void
    let onQuickLook: (URL) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var fileProbeKey: String {
        guard !item.phase.isLive, canAccessFiles(), let url = item.destinationURL, url.isFileURL else { return "" }
        return url.path
    }

    private var typeIcon: NSImage {
        let ending = (item.filename as NSString).pathExtension.lowercased()
        let key = ending as NSString
        if let cached = Self.typeIconCache.object(forKey: key) { return cached }
        let icon = NSWorkspace.shared.icon(for: UTType(filenameExtension: ending) ?? .data)
        Self.typeIconCache.setObject(icon, forKey: key)
        return icon
    }

    // MARK: - Body

    var body: some View {
        let canAccess = canAccessFiles()
        let knownFileURL =
            canAccess && isKnownExisting && item.destinationURL?.isFileURL == true ? item.destinationURL : nil
        let completedFileURL = item.phase.isComplete ? knownFileURL : nil
        HStack(spacing: 8) {
            Button(action: open) {
                HStack(spacing: 10) {
                    Image(nsImage: (canAccess ? cachedIcon : nil) ?? typeIcon)
                        .resizable().aspectRatio(contentMode: .fit).frame(width: 32, height: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: item.filename).lineLimit(1).truncationMode(.middle)
                        if item.phase.isLive {
                            ProgressView(value: item.progressFraction).progressViewStyle(.linear).controlSize(.small)
                        }
                        if let summary = item.phase.isLive ? item.liveStatusSummary : item.statusSummary {
                            Text(verbatim: summary).font(.system(size: 11)).foregroundStyle(.secondary)
                                .lineLimit(item.phase.canRetry ? 2 : 1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(completedFileURL != nil)
            Group {
                if item.canResume {
                    PopoverRowButton(title: "Resume", symbol: "play.circle.fill") {
                        if canAccessFiles() { downloadCenter.resume(item.id) }
                    }
                } else if item.phase.isLive {
                    PopoverRowButton(title: "Cancel Download", symbol: "xmark.circle.fill") {
                        if canAccessFiles() { downloadCenter.cancel(item.id) }
                    }
                } else if item.phase.canRetry {
                    PopoverRowButton(title: "Allow Download", symbol: "arrow.clockwise.circle.fill") {
                        if canAccessFiles() { downloadCenter.restart(item.id) }
                    }
                } else if knownFileURL != nil {
                    PopoverRowButton(title: "Show in Finder", symbol: "magnifyingglass.circle.fill", action: reveal)
                }
            }
            .buttonStyle(BrowserFieldButtonStyle(size: CGSize(width: Self.actionSize, height: Self.actionSize)))
        }
        .padding(.leading, Self.padding)
        // The symbol, not the round ground around it, ends as far in as the icon starts.
        .padding(.trailing, Self.padding - 4)
        .frame(height: Self.height)
        .background { OrbitRowGround(state: isHovered ? .hovered : .idle, radius: OrbitFlyout.rowRadius) }
        .contentShape(RoundedRectangle(cornerRadius: OrbitFlyout.rowRadius, style: .continuous))
        .onHover { hovering in
            withAnimation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)) { isHovered = hovering }
        }
        .orbitOptionalFileDraggable(completedFileURL)
        .task(id: fileProbeKey) { if !fileProbeKey.isEmpty, let url = item.destinationURL { onProbeFile(url) } }
        .contextMenu {
            let hasFile = validatedFileURL() != nil
            Group {
                if item.phase.isComplete, hasFile {
                    menuItem("Open", symbol: "arrow.up.forward.app", action: open)
                    menuItem("Quick Look", symbol: "eye") { if let url = validatedFileURL() { onQuickLook(url) } }
                }
                if item.canPause { menuItem("Pause", symbol: "pause.circle") { downloadCenter.pause(item.id) } }
                if item.canResume { menuItem("Resume", symbol: "play.circle") { downloadCenter.resume(item.id) } }
                if item.phase.canRetry {
                    menuItem("Allow Download", symbol: "arrow.clockwise.circle.fill") {
                        downloadCenter.restart(item.id)
                    }
                }
                if item.phase.isLive {
                    menuItem("Cancel", symbol: "xmark.circle", role: .destructive) { downloadCenter.cancel(item.id) }
                } else {
                    if hasFile { menuItem("Show in Finder", symbol: "folder", action: reveal) }
                    if item.canPause || item.canResume || item.phase.canRetry || hasFile { Divider() }
                    menuItem("Remove from List", symbol: "xmark.circle") { downloadCenter.clear(item.id) }
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    // MARK: - Actions

    private func validatedFileURL() -> URL? {
        guard canAccessFiles(), let url = item.destinationURL, url.isFileURL,
            FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        return url
    }

    private func open() { if let url = validatedFileURL() { NSWorkspace.shared.open(url) } }
    private func reveal() { if let url = validatedFileURL() { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
    private func menuItem(
        _ title: LocalizedStringKey, symbol: String, role: ButtonRole? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(title, systemImage: symbol, role: role) { if canAccessFiles() { action() } }
    }
}

extension View {
    @ViewBuilder fileprivate func orbitOptionalFileDraggable(_ url: URL?) -> some View {
        if let url { draggable(url) } else { self }
    }
}
