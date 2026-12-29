import SwiftUI

/// Where a window shows Ask: in a tab of its own, or in the sidebar beside a page. Each has a button of its own, side
/// by side wherever Ask is offered.
struct OrbitAskPlace: Hashable, Identifiable {
    // MARK: - Static Variables

    static let tab = Self(
        id: "tab", title: String(localized: "Open Agents in Tab"), symbol: "sparkles",
        help: "\(String(localized: "Open Agents in Tab")) (⇧⌘A)")
    static let sidebar = Self(
        id: "sidebar", title: String(localized: "Open in Sidebar"), symbol: "sidebar.right",
        help: String(localized: "Toggle Agents Sidebar (⌥⌘A)"))
    static let all = [tab, sidebar]

    // MARK: - Variables

    let id: String
    let title: String
    let symbol: String
    /// What its button says while Ask is not there.
    let help: String
}

/// The two buttons of Ask, for a toolbar, a header or a menu to style. Each opens Ask in its place, and puts it away
/// where it already shows.
struct OrbitAskPlaceButtons: View {
    /// Where Ask shows now.
    let shown: OrbitAskPlace?
    let offersSidebar: Bool
    let toggle: @MainActor (OrbitAskPlace) -> Void

    var body: some View {
        ForEach(OrbitAskPlace.all) { place in
            let isShown = place == shown
            let title = isShown ? String(localized: "Hide Agents") : place.title
            Button(title, systemImage: place.symbol) { toggle(place) }
                // The sidebar's shortcut does nothing from a full Ask tab.
                .help(isShown || shown == .tab ? title : place.help)
                .disabled(place == .sidebar && !offersSidebar)
                .accessibilityAddTraits(isShown ? .isSelected : [])
                .accessibilityIdentifier("orbit-ask-place-\(place.id)")
        }
    }
}
