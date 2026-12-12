import Foundation

/// Split View pairing for one Space, over small tab handles (0 = none). `BrowserStore` maps its tab ids to
/// handles, applies the drop, close, or selection here, and writes the result back, so the pairing rules ship as proven.
///
/// `primary` is the leading (left) pane and `secondary` the trailing (right) pane. `active` is the focused tab.
public struct SplitPairingGate: Sendable, Equatable {
    public private(set) var active: Int = 0
    public private(set) var split: Bool = false
    public private(set) var primary: Int = 0
    public private(set) var secondary: Int = 0

    /// A pair that is malformed or doesn't hold the focused tab is dropped, since selecting outside a pair leaves split view.
    public init(active: Int, primary: Int, secondary: Int) {
        if active > 0 {
            self.active = active
            if primary > 0 && secondary > 0 && primary != secondary && (active == primary || active == secondary) {
                self.split = true
                self.primary = primary
                self.secondary = secondary
            }
        }
    }

    // gdp: law a split pairs two distinct tabs, one of them focused, and an ended split leaves no pair: (split implies (primary > 0 and secondary > 0 and primary != secondary and (active == primary or active == secondary))) and (!split implies (primary == 0 and secondary == 0))

    // gdp: law the drop side places the dragged tab: (!old(split) and dragged > 0 and old(active) > 0 and dragged != old(active)) implies (split and (leading implies (primary == dragged and secondary == old(active))) and (!leading implies (primary == old(active) and secondary == dragged)))
    // gdp: law dropping a pane on the opposite side swaps the panes: (old(split) and dragged > 0 and ((dragged == old(primary) and !leading) or (dragged == old(secondary) and leading))) implies (split and primary == old(secondary) and secondary == old(primary))
    // gdp: law replacing one pane keeps the other: (old(split) and dragged > 0 and dragged != old(primary) and dragged != old(secondary) and replacing > 0 and (replacing == old(primary) or replacing == old(secondary))) implies (split and (replacing == old(primary) implies (primary == dragged and secondary == old(secondary))) and (replacing == old(secondary) implies (secondary == dragged and primary == old(primary))))
    /// Drops `dragged` into split view. A pane dropped on the other side swaps the panes. Otherwise `replacing` names the
    /// pane `dragged` takes over, or with no such pane `dragged` lands on its side next to the focused tab.
    public mutating func open(dragged: Int, leading: Bool, replacing: Int) {
        if dragged > 0 {
            if split && (dragged == primary || dragged == secondary) {
                if (dragged == primary && !leading) || (dragged == secondary && leading) {
                    let left = primary
                    primary = secondary
                    secondary = left
                }
            } else if split && replacing > 0 && replacing == primary {
                if active == primary { active = dragged }
                primary = dragged
            } else if split && replacing > 0 && replacing == secondary {
                if active == secondary { active = dragged }
                secondary = dragged
            } else if active > 0 && dragged != active {
                if leading {
                    primary = dragged
                    secondary = active
                } else {
                    primary = active
                    secondary = dragged
                }
                split = true
            }
        }
    }

    // gdp: law closing a pane focuses the surviving pane alone: (old(split) and closing > 0 and (closing == old(primary) or closing == old(secondary))) implies (!split and active > 0 and active != closing and (active == old(primary) or active == old(secondary)))
    /// Closing a pane ends the split and focuses the other pane. Closing any other tab focuses `successor`, the strip's
    /// proven `ActiveTabSelection` pick (0 when no tab remains); a split survives only while that is still one of its panes.
    public mutating func close(closing: Int, successor: Int) {
        if closing > 0 {
            if split && (closing == primary || closing == secondary) {
                if closing == primary {
                    active = secondary
                } else {
                    active = primary
                }
                split = false
                primary = 0
                secondary = 0
            } else {
                if successor > 0 && successor != closing {
                    active = successor
                } else {
                    active = 0
                }
                if split && active != primary && active != secondary {
                    split = false
                    primary = 0
                    secondary = 0
                }
            }
        }
    }

    /// Focuses `selected`. Selecting a tab outside the pair leaves split view, so the address bar and panes agree.
    public mutating func select(selected: Int) {
        if selected > 0 {
            if split && selected != primary && selected != secondary {
                split = false
                primary = 0
                secondary = 0
            }
            active = selected
        }
    }

    /// Leaves split view, keeping the focused pane as the single active tab.
    public mutating func end() {
        split = false
        primary = 0
        secondary = 0
    }
}
