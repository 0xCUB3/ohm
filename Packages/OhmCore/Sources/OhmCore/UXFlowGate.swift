import Foundation

/// Formal UX state-graph gate ("everystate" style) proving zero dead-ends, bounded hop counts,
/// clean Escape unwinding, synchronized modal/expanded/open flags, and Private Space surface isolation.
///
/// Surface codes:
/// 0 = browsing, 1 = commandBar, 2 = sidebarAsk, 3 = fullChat, 4 = routines, 5 = sheet, 6 = privateLocked
public struct UXFlowGate: Sendable, Equatable, Codable {
    public var surface: Int = 0
    public var isPrivateSpace: Bool = false
    public var hasModalSheet: Bool = false
    public var askOpen: Bool = false
    public var askExpanded: Bool = false
    public var hopsToPrimaryGoal: Int = 1
    public var focusStranded: Bool = false

    public init() {}

    // gdp: law Focus is never left stranded across surface transitions: focusStranded == false
    // gdp: law Every primary browser goal stays within 2 hops: hopsToPrimaryGoal <= 2
    // gdp: law Private Spaces never open Ask, Full Chat, or Routines: isPrivateSpace implies (!askOpen && surface != 2 && surface != 3 && surface != 4)
    // gdp: law Closed Ask never leaves expanded mode stale: !askOpen implies !askExpanded
    // gdp: law Expanded chat never remains stuck outside full chat or routines: askExpanded implies (surface == 3 || surface == 4)
    // gdp: law Sheet surface stays synchronized with modal sheet flag: !hasModalSheet implies (surface != 5)

    public mutating func navigate(targetSurface: Int, expanded: Bool) {
        if targetSurface == 1 {
            hasModalSheet = false
            askOpen = false
            askExpanded = false
            surface = 1
            hopsToPrimaryGoal = 1
        } else if targetSurface == 2 || targetSurface == 3 {
            if isPrivateSpace {
                askOpen = false
                askExpanded = false
                hasModalSheet = false
                surface = 6
                hopsToPrimaryGoal = 1
            } else {
                hasModalSheet = false
                askOpen = true
                askExpanded = expanded || targetSurface == 3
                if expanded || targetSurface == 3 {
                    surface = 3
                } else {
                    surface = 2
                }
                hopsToPrimaryGoal = 1
            }
        } else if targetSurface == 4 {
            if isPrivateSpace {
                askOpen = false
                askExpanded = false
                hasModalSheet = false
                surface = 6
                hopsToPrimaryGoal = 1
            } else {
                hasModalSheet = false
                askOpen = true
                surface = 4
                hopsToPrimaryGoal = 2
            }
        } else if targetSurface == 5 {
            hasModalSheet = true
            askOpen = false
            askExpanded = false
            surface = 5
            hopsToPrimaryGoal = 2
        } else {
            hasModalSheet = false
            askOpen = false
            askExpanded = false
            if isPrivateSpace {
                surface = 6
            } else {
                surface = 0
            }
            hopsToPrimaryGoal = 1
        }
        focusStranded = false
    }

    public mutating func switchSpace(toPrivate: Bool) {
        isPrivateSpace = toPrivate
        hasModalSheet = false
        askOpen = false
        askExpanded = false
        if toPrivate {
            surface = 6
        } else {
            surface = 0
        }
        hopsToPrimaryGoal = 1
        focusStranded = false
    }

    public mutating func closeAsk(returnFocusToPage: Bool) {
        askOpen = false
        askExpanded = false
        hasModalSheet = false
        if isPrivateSpace {
            surface = 6
        } else {
            surface = 0
        }
        hopsToPrimaryGoal = 1
        focusStranded = false
    }

    public mutating func pressEscape(inEditor: Bool) {
        if hasModalSheet || surface == 5 {
            hasModalSheet = false
            askOpen = false
            askExpanded = false
            if isPrivateSpace {
                surface = 6
            } else {
                surface = 0
            }
        } else if surface == 1 {
            if isPrivateSpace {
                surface = 6
            } else {
                surface = 0
            }
        } else if surface == 4 {
            if !inEditor {
                if askExpanded {
                    surface = 3
                } else {
                    surface = 2
                }
            }
        } else if surface == 3 {
            askExpanded = false
            surface = 2
        } else if surface == 2 {
            askOpen = false
            askExpanded = false
            surface = 0
        }
        hopsToPrimaryGoal = 1
        focusStranded = false
    }
}
