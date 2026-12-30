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
    /// What the selected tab keeps clear of its buttons: the close button's place and a little of the address.
    static let selectedReserve: CGFloat = 56

    private static let iconSize: CGFloat = OrbitSidebarMetrics.iconSize
    private static let spacing: CGFloat = 5
    private static let closeCenter: CGFloat = 15.5
    private static let audioSize: CGFloat = 18
    private static let audioInset: CGFloat = 5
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
    /// Where a listed tab's speaker lies, or nil while it is silent. It never shares a point with the close button.
    let audio: ClosedRange<CGFloat>?
    /// Whether the speaker has the icon's place, in a tab too narrow for both. Such a tab has no close button, which
    /// would come just where the person goes to mute it.
    let audioReplacesIcon: Bool

    var titleLeading: CGFloat { iconLeading + Self.iconSize + Self.spacing }
    /// Where the close button takes clicks, or nil where the tab has none.
    var close: ClosedRange<CGFloat>? {
        audioReplacesIcon ? nil : (closeCenter - Self.closeSize / 2)...(closeCenter + Self.closeSize / 2)
    }
    /// Whether the close button takes the icon's place, where there is none beside it.
    var closeReplacesIcon: Bool { iconLeading < Self.clearOfClose }

    // MARK: - Initializers

    private init(
        iconLeading: CGFloat, titleWidth: CGFloat?, closeCenter: CGFloat = Self.closeCenter,
        audio: ClosedRange<CGFloat>? = nil, audioReplacesIcon: Bool = false
    ) {
        self.iconLeading = iconLeading
        self.titleWidth = titleWidth
        self.closeCenter = closeCenter
        self.audio = audio
        self.audioReplacesIcon = audioReplacesIcon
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
    static func listed(width: CGFloat, title: CGFloat, hasAudio: Bool) -> Self {
        let lead = iconSize + spacing
        let audioLeading = width - audioInset - audioSize
        let audio = hasAudio ? audioLeading...(audioLeading + audioSize) : nil
        let room = (hasAudio ? audioLeading + 3 : width) - listedTrailing - listedLeading - lead
        guard room >= minimumTitleWidth else {
            let center = width / 2
            let iconLeading = center - iconSize / 2
            let closeCenter = iconLeading < clearOfClose ? center : closeCenter
            guard hasAudio, max(closeCenter + closeSize / 2, iconLeading + iconSize) > audioLeading else {
                return Self(iconLeading: iconLeading, titleWidth: nil, closeCenter: closeCenter, audio: audio)
            }
            return Self(
                iconLeading: iconLeading, titleWidth: nil,
                audio: (center - audioSize / 2)...(center + audioSize / 2), audioReplacesIcon: true)
        }
        return Self(
            iconLeading: min(
                max(listedLeading, (width - lead - title) / 2), listedLeading + max(0, room - title)),
            titleWidth: min(title, room), audio: audio)
    }

    // MARK: - Actions - Presentation

    /// Whether another button lies where the icon would be.
    func hidesIcon(showsClose: Bool) -> Bool { audioReplacesIcon || (showsClose && closeReplacesIcon) }
}
