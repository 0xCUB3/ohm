import Foundation

/// Index model of one Space's visible tab strip and its active tab. `BrowserStore` builds it from the
/// strip, applies the close, and reads back which tab to select, so the successor rule ships as proven.
public struct ActiveTabSelection: Sendable, Equatable {
    public private(set) var count: Int = 0
    public private(set) var activeIndex: Int = 0
    public private(set) var hasActive: Bool = false

    /// A missing or stale `activeIndex` falls back to the first tab, so a non-empty strip always has a selection.
    public init(count: Int, activeIndex: Int) {
        self.count = count > 0 ? count : 0
        if self.count > 0 {
            hasActive = true
            if activeIndex >= 0 && activeIndex < self.count {
                self.activeIndex = activeIndex
            }
        }
    }

    // gdp: law remaining tabs always keep an active selection: count > 0 implies hasActive
    // gdp: law selection always points at a remaining tab: hasActive implies (activeIndex >= 0 and activeIndex < count)
    // gdp: law empty strip has no selection: count == 0 implies (!hasActive and activeIndex == 0)

    // gdp: law closing the active tab selects an adjacent tab: (index == old(activeIndex) and old(count) > 1) implies (activeIndex == index or activeIndex + 1 == index)
    // gdp: law closing a tab before the selection keeps the same tab selected: (index >= 0 and index < old(activeIndex)) implies activeIndex + 1 == old(activeIndex)
    // gdp: law closing a tab after the selection never moves it: index > old(activeIndex) implies activeIndex == old(activeIndex)
    /// Closing the active tab selects the tab that slides into its slot, or its left neighbor when it was last.
    /// Closing another tab keeps the same tab selected, shifting its index when the closed tab sat before it.
    public mutating func close(at index: Int) {
        guard index >= 0 && index < count else { return }
        count -= 1
        if index < activeIndex || (index == activeIndex && activeIndex == count && count > 0) {
            activeIndex -= 1
        }
        if count == 0 {
            activeIndex = 0
            hasActive = false
        }
    }
}
