import SwiftUI

/// Where a window shows Ask: in a tab of its own, or in the sidebar beside a page. The Ask button opens the one the
/// person chose last.
struct OrbitAskPlace: RawRepresentable, Hashable, Identifiable {
    // MARK: - Static Variables

    static let storageKey = "ohm.ask.place"
    static let tab = Self(
        "tab", String(localized: "Open in Tab"), "arrow.up.left.and.arrow.down.right",
        help: String(localized: "Open Ask in Tab"))
    static let sidebar = Self(
        "sidebar", String(localized: "Open in Sidebar"), "sidebar.right",
        help: String(localized: "Toggle Ask Sidebar (⌥⌘A)"))
    static let all = [tab, sidebar]
    /// A tab, as on iPhone and iPad.
    static let standard = tab

    // MARK: - Variables

    let rawValue: String
    let title: String
    let symbol: String
    /// What the Ask button says while it opens Ask here.
    let help: String
    var id: String { rawValue }
    var other: Self { Self.all.first { $0 != self } ?? self }

    // MARK: - Initializers

    private init(_ id: String, _ title: String, _ symbol: String, help: String) {
        rawValue = id
        self.title = title
        self.symbol = symbol
        self.help = help
    }

    init?(rawValue: String) {
        guard let place = Self.all.first(where: { $0.rawValue == rawValue }) else { return nil }
        self = place
    }
}

/// The menu of the Ask button: both places, with the one a click opens checked. Choosing one opens Ask there and makes
/// it the button's.
struct OrbitAskPlaceMenuItems: View {
    let place: OrbitAskPlace
    let offersSidebar: Bool
    let open: @MainActor (OrbitAskPlace) -> Void

    var body: some View {
        ForEach(OrbitAskPlace.all) { item in
            let isOn = Binding(get: { item == place }, set: { _ in open(item) })
            Toggle(item.title, systemImage: item.symbol, isOn: isOn).disabled(item == .sidebar && !offersSidebar)
        }
        .labelStyle(.titleAndIcon)
    }
}
