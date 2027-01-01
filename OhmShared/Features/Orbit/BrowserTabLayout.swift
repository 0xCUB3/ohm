import SwiftUI

/// Vertical tabs keep the address in the page toolbar even when the sidebar is hidden.
struct BrowserTabLayout: RawRepresentable, Hashable, Identifiable {
    // MARK: - Static Variables

    static let storageKey = "ohm.browser.tabLayout"
    static let standard = Self("standard", String(localized: "Separate"), "rectangle.topthird.inset.filled")
    static let compact = Self("compact", String(localized: "Compact"), "rectangle.compress.vertical", inline: true)
    static let vertical = Self("vertical", String(localized: "Vertical"), "sidebar.left", sidebar: true)
    static let all = [standard, compact, vertical]
    static var preferred: Self {
        UserDefaults.standard.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? .standard
    }

    // MARK: - Variables

    let rawValue: String
    let title: String
    let symbol: String
    let inline: Bool
    let showsSidebar: Bool
    var id: String { rawValue }
    /// New tabs go to the trailing end of a tab bar and to the top of the sidebar.
    var defaultNewTabPosition: NewTabPosition { showsSidebar ? .top : .bottom }
    var initialColumns: NavigationSplitViewVisibility { showsSidebar ? .all : .detailOnly }

    // MARK: - Initializers

    private init(_ id: String, _ title: String, _ symbol: String, inline: Bool = false, sidebar: Bool = false) {
        rawValue = id
        self.title = title
        self.symbol = symbol
        self.inline = inline
        showsSidebar = sidebar
    }

    init?(rawValue: String) {
        guard let layout = Self.all.first(where: { $0.rawValue == rawValue }) else { return nil }
        self = layout
    }

    // MARK: - Actions - Presentation

    func title(for position: NewTabPosition, layoutDirection: LayoutDirection = .leftToRight) -> String {
        if showsSidebar { return String(localized: position.title) }
        let leftPosition: NewTabPosition = layoutDirection == .rightToLeft ? .bottom : .top
        return position == leftPosition ? String(localized: "Left") : String(localized: "Right")
    }

    func hasSeparateStrip(supportsInlineEditing: Bool) -> Bool {
        !(inline && supportsInlineEditing) && !showsSidebar
    }

    // MARK: - Actions - Selection

    /// Apply the new orientation's default once at the picker, even when only Settings is open.
    @MainActor
    static func selection(for layout: Binding<Self>, preferences: BrowserAppPreferenceStore = .shared) -> Binding<Self>
    {
        Binding(
            get: { layout.wrappedValue },
            set: { choice in
                if choice.showsSidebar != layout.wrappedValue.showsSidebar {
                    preferences.newTabPosition = choice.defaultNewTabPosition
                }
                layout.wrappedValue = choice
            })
    }
}
