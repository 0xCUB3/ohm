import SwiftUI

/// Where a window shows Ask: in a tab of its own, or in the sidebar beside a page. Each has a button of its own, side
/// by side wherever Ask is offered.
struct OrbitAskPlace: Equatable, Identifiable {
    // MARK: - Static Variables

    static let tab = Self(
        id: "tab", title: { AgentTerminology.shared.openInTab }, symbol: "sparkles",
        help: { "\(AgentTerminology.shared.openInTab) (⇧⌘A)" })
    static let sidebar = Self(
        id: "sidebar", title: { String(localized: "Open in Sidebar") }, symbol: "sidebar.right",
        help: {
            AgentTerminology.shared.clankerMode
                ? String(localized: "Toggle Clankers Sidebar (⌥⌘A)") : String(localized: "Toggle Agents Sidebar (⌥⌘A)")
        })
    static let all = [tab, sidebar]

    // MARK: - Variables

    let id: String
    let title: @MainActor () -> String
    let symbol: String
    /// What its button says while Ask is not there.
    let help: @MainActor () -> String

    // MARK: - Actions - Identity

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

/// The two buttons of Ask, for a toolbar, a header or a menu to style. Each opens Ask in its place, and puts it away
/// where it already shows.
struct OrbitAskPlaceButtons: View {
    // MARK: - Variables

    /// Where Ask shows now.
    let shown: OrbitAskPlace?
    let offersSidebar: Bool
    let toggle: @MainActor (OrbitAskPlace) -> Void

    // MARK: - Body

    var body: some View {
        ForEach(OrbitAskPlace.all) { place in
            let isShown = place == shown
            let title = isShown ? String(localized: AgentTerminology.shared.hide) : place.title()
            Button(title, systemImage: place.symbol) { toggle(place) }
                // The sidebar's shortcut does nothing from a full Ask tab.
                .help(isShown || shown == .tab ? title : place.help())
                .disabled(place == .sidebar && !offersSidebar)
                .accessibilityAddTraits(isShown ? .isSelected : [])
                .accessibilityIdentifier("orbit-ask-place-\(place.id)")
        }
    }
}
