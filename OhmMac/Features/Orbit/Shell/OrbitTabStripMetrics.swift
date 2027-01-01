import SwiftUI

/// What a strip's layout follows from besides its tabs. The strip draws from it, and a drag asks it where everything
/// would lie for a place the tab has only just taken, without waiting for the strip to be drawn again.
@MainActor
struct OrbitTabStripMetrics {
    // MARK: - Types

    /// How the strip's tabs share their room.
    struct Tabs {
        let widths: [CGFloat]
        let minimumWidth: CGFloat
        let inset: CGFloat
        let visibleWidth: CGFloat
        let selectedEntryID: UUID?

        var contentWidth: CGFloat {
            widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * OrbitTabStripLayout.spacing
        }
        var overflows: Bool { contentWidth > visibleWidth + 1 }
        /// What a tab that isn't selected takes.
        var share: CGFloat { widths.min() ?? visibleWidth }
    }

    struct Layout {
        /// The strip with what is lifted in its place.
        let strip: OrbitTabStripModel
        let pins: [TabStateModel]
        let menuPins: [TabStateModel]
        let tabs: Tabs
        /// Where the compact strip's capsules lie, or nil in the separate one.
        let plan: OrbitCompactStripPlan?
        let geometry: OrbitTabStripGeometry
    }

    // MARK: - Static Variables

    /// A pin's place in the separate strip.
    static let pinWidth: CGFloat = 37
    private static let splitMemberMinimumWidth: CGFloat = 76
    private static let separateMinimumWidth: CGFloat = 107
    private static let separateInset: CGFloat = 2

    // MARK: - Variables

    let isCompact: Bool
    let width: CGFloat
    /// The page's center, and the widest a tab gets beside it, in the compact strip.
    let center: CGFloat
    let tabWidth: CGFloat
    var heldCount: Int?
    let cache: OrbitTabStripCache

    // MARK: - Actions - Layout

    /// The distance from the leading edge of `x`, which is from the left.
    func leading(of x: CGFloat, in direction: LayoutDirection) -> CGFloat {
        direction == .rightToLeft ? width - x : x
    }

    func layout(of content: OrbitTabStripModel, holding lift: OrbitTabStripModel.Lift?) -> Layout {
        let strip = content.holding(lift)
        let (pins, menuPins) = shownPins(of: strip, lifted: lift?.entry.id)
        return isCompact
            ? compactLayout(of: strip, pins: pins, menuPins: menuPins, lift: lift)
            : separateLayout(of: strip, pins: pins, menuPins: menuPins, lift: lift)
    }

    /// The pins on show and those a menu has. One that is open in the compact strip or dragged always shows.
    private func shownPins(
        of strip: OrbitTabStripModel, lifted: UUID?
    ) -> (shown: [TabStateModel], menu: [TabStateModel]) {
        let pins = strip.pins
        let slots = max(1, Int((width * 0.4) / Self.pinWidth))
        let rest = pins.dropFirst(pins.count > slots ? slots - 1 : pins.count)
        let isKept = { (pin: TabStateModel) in pin.id == lifted || isCompact && pin.id == strip.selectedID }
        return (pins.prefix(pins.count - rest.count) + rest.filter(isKept), rest.filter { !isKept($0) })
    }

    private func separateLayout(
        of strip: OrbitTabStripModel, pins: [TabStateModel], menuPins: [TabStateModel],
        lift: OrbitTabStripModel.Lift?
    ) -> Layout {
        let menuLength = menuPins.isEmpty ? 0 : Self.pinWidth
        let pinsWidth = CGFloat(pins.count) * Self.pinWidth + menuLength
        let agentsWidth = strip.agents.isEmpty ? 0 : OrbitAgentTabsButton.width
        let tabs = tabs(of: strip, available: width - pinsWidth - agentsWidth, selectedMinimum: 0)
        let row = pinRow(
            pins, of: strip, hasMenu: !menuPins.isEmpty, lift: lift, start: 0, length: { _ in Self.pinWidth },
            spacing: 0)
        return Layout(
            strip: strip, pins: pins, menuPins: menuPins, tabs: tabs, plan: nil,
            geometry: geometry(
                of: strip, lift: lift, pins: row, menuLength: menuLength, pinLength: Self.pinWidth, tabs: tabs,
                tabsStart: pinsWidth, selectedMinimum: 0))
    }

    private func compactLayout(
        of strip: OrbitTabStripModel, pins: [TabStateModel], menuPins: [TabStateModel],
        lift: OrbitTabStripModel.Lift?
    ) -> Layout {
        let selectedID = strip.selectedID
        let isPinOpen = pins.contains { $0.id == selectedID }
        let isAgentOpen = strip.isAgentOpen
        let hidesTabs = strip.entries.isEmpty && (isPinOpen || isAgentOpen)
        let agentsWidth = strip.agents.isEmpty ? 0 : OrbitAgentTabsButton.width
        let plan = OrbitCompactStripPlan(
            room: width, center: center, tabWidth: tabWidth, pinCount: pins.count + (menuPins.isEmpty ? 0 : 1),
            isPinOpen: isPinOpen,
            tabCount: hidesTabs ? 0 : max(1, strip.entries.count, heldCount ?? 0) + strip.listing.extraSplitSlots,
            agentsWidth: agentsWidth, isAgentOpen: isAgentOpen)
        let tabsWidth = plan.tabs.map { $0.upperBound - $0.lowerBound } ?? 0
        let tabs = tabs(
            of: strip, available: max(0, tabsWidth - agentsWidth - (isAgentOpen ? plan.openWidth : 0)),
            selectedMinimum: isPinOpen || isAgentOpen ? 0 : plan.selectedMinimum)
        let tile = OrbitCompactTabLayout.height
        let row = pinRow(
            pins, of: strip, hasMenu: !menuPins.isEmpty, lift: lift, start: plan.pins?.lowerBound ?? 0,
            length: { $0.id == selectedID ? plan.openWidth : tile }, spacing: OrbitTabStripLayout.spacing)
        let isLiftedOpen = selectedID != nil && lift?.entry.id == selectedID
        return Layout(
            strip: strip, pins: pins, menuPins: menuPins, tabs: tabs, plan: plan,
            geometry: geometry(
                of: strip, lift: lift, pins: row, menuLength: menuPins.isEmpty ? 0 : OrbitCompactStripPlan.pinStride,
                pinLength: isLiftedOpen ? plan.openWidth : tile, tabs: tabs,
                tabsStart: plan.tabs?.lowerBound ?? plan.pins?.upperBound ?? 0,
                selectedMinimum: plan.selectedMinimum))
    }

    // MARK: - Actions - Tabs

    /// - Parameter selectedMinimum: The least the selected tab takes, which the others make room for.
    private func tabs(of strip: OrbitTabStripModel, available: CGFloat, selectedMinimum: CGFloat) -> Tabs {
        // A split's entry has an ID of its own, which none of its tabs has.
        let selectedEntryID = strip.entryID(for: strip.selectedID)
        let inset = min(isCompact ? OrbitCompactTabLayout.inset : Self.separateInset, max(0, available) / 2)
        let visibleWidth = max(0, available - inset * 2)
        let minimumWidth = isCompact ? OrbitCompactTabLayout.minimumWidth : Self.separateMinimumWidth
        let widths = cache.widths(
            for: .init(
                memberCounts: strip.listing.memberCounts, visibleWidth: visibleWidth, minimumWidth: minimumWidth,
                splitMemberMinimumWidth: Self.splitMemberMinimumWidth, heldCount: heldCount,
                selectedMinimum: selectedMinimum,
                selectedIndex: selectedMinimum > 0 ? selectedEntryID.flatMap { strip.listing.indexByID[$0] } : nil))
        return Tabs(
            widths: widths, minimumWidth: minimumWidth, inset: inset, visibleWidth: visibleWidth,
            selectedEntryID: selectedEntryID)
    }

    // MARK: - Actions - Geometry

    private func pinRow(
        _ pins: [TabStateModel], of strip: OrbitTabStripModel, hasMenu: Bool, lift: OrbitTabStripModel.Lift?,
        start: CGFloat, length: (TabStateModel) -> CGFloat, spacing: CGFloat
    ) -> OrbitTabStripRow {
        let lifted = pins.firstIndex { $0.id == lift?.entry.id }
        // Pins shown out of turn come last, and no place after them is a pin's own.
        let inTurn = hasMenu ? zip(pins, strip.pins).prefix { $0.id == $1.id }.count : pins.count
        let others = inTurn - (lifted.map { $0 < inTurn } == true ? 1 : 0)
        return OrbitTabStripRow(
            start: start, lengths: pins.map(length), spacing: spacing, lifted: lifted,
            places: lift?.canPin == true ? 0...max(0, others) : nil)
    }

    private func geometry(
        of strip: OrbitTabStripModel, lift: OrbitTabStripModel.Lift?, pins: OrbitTabStripRow, menuLength: CGFloat,
        pinLength: CGFloat, tabs: Tabs, tabsStart: CGFloat, selectedMinimum: CGFloat
    ) -> OrbitTabStripGeometry {
        let lifted = lift.flatMap { strip.listing.indexByID[$0.entry.id] }
        let isSelected = lift.map { $0.entry.tabs.contains { $0.id == strip.selectedID } } == true
        let start = tabsStart + tabs.inset
        return OrbitTabStripGeometry(
            width: width, pins: pins,
            tabs: OrbitTabStripRow(
                start: start, lengths: tabs.widths, spacing: OrbitTabStripLayout.spacing, lifted: lifted,
                places: lift.flatMap(strip.places)),
            refusesPins: lift?.isRefusedByPins == true, menuLength: menuLength,
            viewport: start...(start + tabs.visibleWidth), pinLength: pinLength,
            tabLength: lifted.map { tabs.widths[$0] } ?? max(tabs.share, isSelected ? selectedMinimum : 0))
    }
}
