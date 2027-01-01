import CoreGraphics

// MARK: - Types

/// A place among a strip's pins or among its tabs.
struct OrbitTabStripPlace: Equatable {
    let isPinned: Bool
    let index: Int
}

/// Where a horizontal strip's pins and tabs lie, and which place among them a dragged tab takes. Every distance is from
/// the strip's leading edge, so it is the same in both writing directions.
struct OrbitTabStripGeometry: Equatable {
    // MARK: - Static Variables

    /// How far a tab goes past the pins' end, or a strip's start without pins, before it changes sides.
    private static let slop: CGFloat = 6
    /// A pin's length, or near it, in either strip.
    private static let tile: CGFloat = 36
    /// How much of what a dragged tab is past the visible tabs they scroll by in one frame.
    private static let scrollShare: CGFloat = 0.12
    private static let maximumScroll: CGFloat = 14

    // MARK: - Variables

    let width: CGFloat
    let pins: OrbitTabStripRow
    let tabs: OrbitTabStripRow
    /// Whether the dragged tab finds the pins full. Held over them it goes back to where it was.
    let refusesPins: Bool
    /// What the menu of more pins takes after the pins.
    let menuLength: CGFloat
    /// Where the tabs show. They scroll under it.
    let viewport: ClosedRange<CGFloat>
    /// How long the dragged tab is among the pins, and among the tabs.
    let pinLength: CGFloat
    let tabLength: CGFloat

    /// Where the pins end without the dragged one.
    private var pinsEnd: CGFloat { pins.endOfOthers + menuLength }
    /// Whether there are pins besides the dragged tab, if only in their menu.
    private var hasOtherPins: Bool { !pins.isEmptyOfOthers || menuLength > 0 }
    var tabsOverflow: Bool {
        tabs.start(of: tabs.lengths.count) - tabs.spacing > viewport.upperBound + 1
    }

    // MARK: - Actions - Places

    /// The place a tab takes while the pointer, `fraction` of the tab's length into it, is at `pointer`. A pin gives its
    /// place up only well past the others, so a tab at their edge never goes back and forth.
    /// - Parameter home: Where the tab came from, or nil for one from elsewhere.
    func place(
        at pointer: CGFloat, holding fraction: CGFloat, from current: OrbitTabStripPlace?,
        home: OrbitTabStripPlace?, scroll: CGFloat
    ) -> OrbitTabStripPlace? {
        if refusesPins, hasOtherPins, reachesPins(at: pointer, holding: fraction) { return home }
        let isPinned = isAmongPins(at: pointer, holding: fraction, from: current)
        let row = isPinned ? pins : tabs
        let leading = pointer - fraction * length(isPinned: isPinned) + (isPinned ? 0 : scroll)
        guard let index = row.index(at: leading) else { return current }
        if current?.isPinned == isPinned, index == row.lifted { return current }
        return OrbitTabStripPlace(isPinned: isPinned, index: index)
    }

    private func isAmongPins(
        at pointer: CGFloat, holding fraction: CGFloat, from current: OrbitTabStripPlace?
    ) -> Bool {
        guard pins.places != nil else { return false }
        guard tabs.places != nil else { return true }
        if current?.isPinned == true {
            return pointer <= pinsEnd + Self.tile * 1.5 || pointer - fraction * pinLength <= pinsEnd + Self.slop
        }
        return reachesPins(at: pointer, holding: fraction)
    }

    /// Whether a tab that isn't a pin is held over the pins. The first pin has no others to show where pins are, so it
    /// takes a whole tile's reach to make it.
    private func reachesPins(at pointer: CGFloat, holding fraction: CGFloat) -> Bool {
        let reach = hasOtherPins ? Self.tile / 2 : Self.tile
        return pointer < pinsEnd + reach && pointer - fraction * tabLength < pinsEnd - Self.slop
    }

    func length(isPinned: Bool) -> CGFloat { isPinned ? pinLength : tabLength }

    // MARK: - Actions - Position

    /// Where a tab `length` long starts while the pointer holds it, which keeps it inside the strip.
    func start(at pointer: CGFloat, holding fraction: CGFloat, length: CGFloat) -> CGFloat {
        max(0, min(pointer - fraction * length, width - length))
    }

    /// Where the dragged tab lies once it is dropped.
    func restingStart(scroll: CGFloat) -> CGFloat? {
        if let index = pins.lifted { return pins.start(of: index) }
        guard let index = tabs.lifted else { return nil }
        let start = tabs.start(of: index) - scroll
        return max(viewport.lowerBound, min(start, viewport.upperBound - tabLength))
    }

    /// How far the tabs scroll in a frame while a dragged tab reaches past the ones in sight.
    func scrollStep(at pointer: CGFloat, holding fraction: CGFloat) -> CGFloat {
        let start = pointer - fraction * tabLength
        let past = min(0, start - viewport.lowerBound) + max(0, start + tabLength - viewport.upperBound)
        return max(-Self.maximumScroll, min(past * Self.scrollShare, Self.maximumScroll))
    }
}
