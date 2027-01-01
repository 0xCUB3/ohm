import SwiftUI

/// A horizontal strip's pins, its open tabs with each folder's in their place, and its agents' tabs, as it shows them. A
/// dragged tab already lies where it would drop, so the others make room for it before the core hears of it.
@MainActor
struct OrbitTabStripModel {
    // MARK: - Types

    /// A tab, or the tabs of a split.
    struct Entry: Identifiable {
        let id: UUID
        let tabs: [TabStateModel]
    }

    /// The entries in order, with what finds one of them.
    struct Listing {
        let entries: [Entry]
        let ids: [UUID]
        let memberCounts: [Int]
        let idByTabID: [UUID: UUID]
        let indexByID: [UUID: Int]
        let extraSplitSlots: Int

        init(_ entries: [Entry]) {
            self.entries = entries
            ids = entries.map(\.id)
            memberCounts = entries.map(\.tabs.count)
            idByTabID = Dictionary(
                entries.flatMap { entry in entry.tabs.map { ($0.id, entry.id) } }, uniquingKeysWith: { $1 })
            indexByID = Dictionary(entries.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { $1 })
            extraSplitSlots = memberCounts.reduce(0) { $0 + max(0, $1 - 1) }
        }
    }

    /// What a person lifted from a strip, and where it would drop. Without a place it has left the strip.
    struct Lift {
        let entry: Entry
        let canPin: Bool
        var place: OrbitTabStripPlace?

        /// Whether it is a tab the pins have no room for. A split or a Start Page is no pin to begin with.
        @MainActor var isRefusedByPins: Bool {
            !canPin && entry.tabs.count == 1 && entry.tabs.first?.isStartPage == false
        }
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
    let listing: Listing
    let agents: [OrbitAgentTabGroup]
    let selectedID: UUID?
    let isAgentTabSelected: Bool

    var entries: [Entry] { listing.entries }
    var isAgentOpen: Bool { isAgentTabSelected && !agents.isEmpty }
    /// Every tab the strip lists, which tells it when one goes.
    var tabIDs: [UUID] { pins.map(\.id) + entries.flatMap { $0.tabs.map(\.id) } }

    // MARK: - Initializers

    static func make(
        in model: BrowserRootModel, ask: AskSessionStore?, cache: OrbitTabStripCache
    ) -> OrbitTabStripModel? {
        guard let space = model.browser.shownSpace, !model.spaceAccess.isLocked(space) else { return nil }
        let shownTab = model.browser.shownTab
        let shownCards = model.browser.shownCards
        let isAgentSelected = shownCards.count == 1 && shownTab?.placement == .agent
        return OrbitTabStripModel(
            space: space, pins: space.shownPins,
            listing: cache.listing(in: space, shownCards: shownCards, isAgentTabSelected: isAgentSelected),
            agents: model.agentTabGroups(in: space, ask: ask), selectedID: shownTab?.id,
            isAgentTabSelected: isAgentSelected)
    }

    // MARK: - Actions - Queries

    func entryID(for tabID: UUID?) -> UUID? {
        tabID.flatMap { listing.idByTabID[$0] }
    }

    func structuralIdentity(compact: Bool, heldCount: Int?) -> StructuralIdentity {
        let showsSelection = compact && (entries.count + (pins.isEmpty ? 0 : 1) + (agents.isEmpty ? 0 : 1) > 1)
        return StructuralIdentity(
            entryIDs: listing.ids, pinIDs: pins.map(\.id), hasAgents: !agents.isEmpty,
            selectedKey: showsSelection ? selectedID : nil, heldCount: heldCount)
    }

    // MARK: - Actions - Lifting

    /// The pin or entry that shows `tabID`, lifted in its own place.
    func lifting(_ tabID: UUID, canPin: Bool) -> Lift? {
        if let index = pins.firstIndex(where: { $0.id == tabID }) {
            return Lift(
                entry: Entry(id: tabID, tabs: [pins[index]]), canPin: true,
                place: OrbitTabStripPlace(isPinned: true, index: index))
        }
        guard let index = entryID(for: tabID).flatMap({ listing.indexByID[$0] }) else { return nil }
        let entry = entries[index]
        return Lift(
            entry: entry, canPin: canPin && entry.tabs.count == 1 && entry.tabs.first?.isStartPage == false,
            place: OrbitTabStripPlace(isPinned: false, index: index))
    }

    /// The strip with what is lifted in the place it would drop, or without it while it has none. A tab lifted out of a
    /// split leaves the others there.
    func holding(_ lift: Lift?) -> OrbitTabStripModel {
        guard let lift else { return self }
        let lifted = Set(lift.entry.tabs.map(\.id))
        var pins = pins.filter { !lifted.contains($0.id) }
        var entries = entries.compactMap { entry -> Entry? in
            let rest = entry.tabs.filter { !lifted.contains($0.id) }
            guard rest.count != entry.tabs.count else { return entry }
            return rest.first.map { Entry(id: rest.count > 1 ? entry.id : $0.id, tabs: rest) }
        }
        if let place = lift.place {
            if place.isPinned, let tab = lift.entry.tabs.first {
                pins.insert(tab, at: min(place.index, pins.count))
            } else {
                entries.insert(lift.entry, at: min(place.index, entries.count))
            }
        }
        return OrbitTabStripModel(
            space: space, pins: pins, listing: Listing(entries), agents: agents, selectedID: selectedID,
            isAgentTabSelected: isAgentTabSelected)
    }

    /// `lift` in the place it has here, among what `now` lists: between the same two neighbors, or at the same end. Nil
    /// once they no longer lie side by side, as when one has been pinned, moved or closed since this strip was drawn.
    func carrying(_ lift: Lift, into now: OrbitTabStripModel) -> Lift? {
        guard let place = lift.place else { return nil }
        var carried = lift
        carried.place = nil
        let drawn = holding(carried).ids(pinned: place.isPinned)
        let listed = now.holding(carried).ids(pinned: place.isPinned)
        let index = min(place.index, drawn.count)
        let next = drawn.dropFirst(index).first
        guard let found = next == nil ? listed.count : listed.firstIndex(where: { $0 == next }),
            listed.prefix(found).last == drawn.prefix(index).last
        else { return nil }
        carried.place = OrbitTabStripPlace(isPinned: place.isPinned, index: found)
        return carried
    }

    private func ids(pinned: Bool) -> [UUID] { pinned ? pins.map(\.id) : listing.ids }

    /// The places among the tabs that `lift` can take. A saved tab on show stays before the open ones and a Start Page
    /// after them, and a Start Page itself goes nowhere.
    func places(for lift: Lift) -> ClosedRange<Int>? {
        let index = listing.indexByID[lift.entry.id]
        if lift.entry.tabs.first?.isStartPage == true { return index.map { $0...$0 } }
        let others = entries.filter { $0.id != lift.entry.id }
        let first = others.prefix { $0.tabs.first?.placement != .current }.count
        let last = others.count - others.reversed().prefix { $0.tabs.first?.isStartPage == true }.count
        return first...max(first, last)
    }

    /// Where the core puts `lift` for it to lie where this strip, which holds it, shows it. Between a folder's tabs it
    /// goes into the folder, and at the folder's edge only a tab of its own stays in it.
    func gap(for lift: Lift) -> SidebarListGap? {
        guard let place = lift.place else { return nil }
        if place.isPinned {
            return SidebarListGap(
                section: .pinned, folderID: nil, beforeRowID: pins.dropFirst(place.index + 1).first?.id)
        }
        let previous = place.index > 0 ? entries.prefix(place.index).last : nil
        let next = entries.dropFirst(place.index + 1).first
        var folderID = lift.entry.tabs.first?.folderID
        var rows: [SidebarRow]
        if let folder = folderID, [previous, next].contains(where: { $0?.tabs.first?.folderID == folder }) {
            rows = space.sidebar.inside(folder).rows
        } else {
            folderID = nil
            rows = space.sidebar.section(.current).rows
            while let previous, let next,
                let folder = rows.first(where: { $0.kind.opensList && shows($0, previous) && shows($0, next) })
            {
                folderID = folder.id
                rows = space.sidebar.inside(folder.id).rows
            }
        }
        return SidebarListGap(
            section: .current, folderID: folderID,
            beforeRowID: next.flatMap { next in rows.first { shows($0, next) }?.id })
    }

    /// Whether `row` is `entry`, or a folder that has it at any depth.
    private func shows(_ row: SidebarRow, _ entry: Entry) -> Bool {
        space.leafRows(of: [row]).contains { leaf in
            leaf.id == entry.id || entry.tabs.contains { leaf.members.contains($0.id) }
        }
    }
}
