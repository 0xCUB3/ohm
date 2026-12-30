import SwiftUI

/// Where a tab of the compact strip has its icon, title and close button, as Safari places them. All of it follows from
/// the tab's width and what it shows, so the close button never lies over the icon or the title.
struct OrbitCompactTabLayout: Equatable {
    // MARK: - Static Variables

    static let height: CGFloat = 36
    /// How far the selected or hovered tab's own capsule lies inside the strip.
    static let inset: CGFloat = 3
    static let pillHeight: CGFloat = height - 2 * inset
    /// The least a tab shows, just its icon.
    static let minimumWidth: CGFloat = 36
    static let closeSize: CGFloat = 20

    private static let iconSize: CGFloat = OrbitSidebarMetrics.iconSize
    private static let spacing: CGFloat = 5
    private static let closeCenter: CGFloat = 15.5
    /// Where an icon starts clear of the close button.
    private static let clearOfClose: CGFloat = 27
    /// Where a listed tab's icon starts at the least, which keeps the close button's place free.
    private static let listedLeading: CGFloat = 28
    private static let listedTrailing: CGFloat = 7
    /// Where the selected tab's icon goes when its address has no room to be centered.
    private static let selectedLeading: CGFloat = 7
    private static let selectedTrailing: CGFloat = 3
    /// The least room a title reads in. A tab with less shows its icon alone.
    private static let minimumTitleWidth: CGFloat = 40

    // MARK: - Variables

    let iconLeading: CGFloat
    /// The room the title has, or nil where the icon stands alone.
    let titleWidth: CGFloat?
    /// Where the close button's center is.
    let closeCenter: CGFloat

    var titleLeading: CGFloat { iconLeading + Self.iconSize + Self.spacing }
    var closeLeading: CGFloat { closeCenter - Self.closeSize / 2 }
    /// Whether the close button takes the icon's place, where there is none beside it.
    var closeReplacesIcon: Bool { iconLeading < Self.clearOfClose }

    // MARK: - Initializers

    private init(iconLeading: CGFloat, titleWidth: CGFloat?, closeCenter: CGFloat = Self.closeCenter) {
        self.iconLeading = iconLeading
        self.titleWidth = titleWidth
        self.closeCenter = closeCenter
    }

    /// The selected tab, whose icon and address are centered on it while they clear its `trailing` buttons. Otherwise
    /// they start at its leading edge, where the close button takes the icon's place.
    static func selected(width: CGFloat, title: CGFloat, trailing: CGFloat) -> Self {
        let lead = iconSize + spacing
        let end = width - trailing - selectedTrailing
        let centered = (width - lead - title) / 2
        // Within a point, so that rounding never moves what fits.
        if centered >= selectedLeading, width - centered <= end + 1 {
            return Self(iconLeading: centered, titleWidth: title)
        }
        return Self(iconLeading: selectedLeading, titleWidth: min(title, max(0, end - selectedLeading - lead)))
    }

    /// A tab that isn't selected. It keeps the close button's place free at any width that shows a title.
    static func listed(width: CGFloat, title: CGFloat, trailing: CGFloat) -> Self {
        let lead = iconSize + spacing
        let room = width - listedLeading - lead - listedTrailing - trailing
        guard room >= minimumTitleWidth else {
            let center = width / 2
            let iconLeading = center - iconSize / 2
            return Self(
                iconLeading: iconLeading, titleWidth: nil,
                closeCenter: iconLeading < clearOfClose ? center : closeCenter)
        }
        return Self(
            iconLeading: max(listedLeading, (width - lead - title) / 2), titleWidth: min(title, room))
    }
}
