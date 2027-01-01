import SwiftUI

/// Where the compact strip's pins and tabs lie along the toolbar's room, from its leading edge. As in Safari, the pins
/// have a capsule of their own there, and the tabs are centered on the page in what they leave.
@MainActor
struct OrbitCompactStripPlan {
    // MARK: - Static Variables

    static let pinStride: CGFloat = OrbitCompactTabLayout.height + OrbitTabStripLayout.spacing
    static let dividerWidth: CGFloat = 1.5
    static let dividerHeight: CGFloat = 24
    /// Between the pins' capsule and the tabs', with the divider in the middle on whole pixels.
    private static let pinGap: CGFloat = 4.5
    static let dividerInset: CGFloat = (pinGap - dividerWidth) / 2
    private static let selectedWidths: ClosedRange<CGFloat> = 128...280
    /// The least the tabs keep beside an open pin or agent's tab: one of them, inside the capsule.
    private static let tabsMinimum: CGFloat = OrbitCompactTabLayout.minimumWidth + 2 * OrbitCompactTabLayout.inset

    // MARK: - Variables

    let pins: ClosedRange<CGFloat>?
    /// The tabs' capsule, or nil where an open pin is all there is.
    let tabs: ClosedRange<CGFloat>?
    /// The width of the pin or agent's tab that has the address, which isn't among the tabs.
    let openWidth: CGFloat
    let selectedMinimum: CGFloat

    // MARK: - Initializers

    /// - Parameters:
    ///   - center: The page's center in `room`.
    ///   - pinCount: The pins and their menu, the open one included.
    init(
        room: CGFloat, center: CGFloat, tabWidth: CGFloat, pinCount: Int, isPinOpen: Bool, tabCount: Int,
        agentsWidth: CGFloat, isAgentOpen: Bool
    ) {
        let minimum = min(Self.selectedWidths.upperBound, max(Self.selectedWidths.lowerBound, room / 3))
        let pinTiles = CGFloat(pinCount) * Self.pinStride - (pinCount > 0 ? OrbitTabStripLayout.spacing : 0)
        let tileSpace = pinTiles - OrbitCompactTabLayout.height
        selectedMinimum = minimum
        guard tabCount > 0 || agentsWidth > 0 else {
            openWidth = max(0, min(tabWidth, room - tileSpace))
            pins = BrowserToolbarState.stripSpan(in: 0...room, around: center, most: tileSpace + openWidth)
            tabs = nil
            return
        }
        let others =
            (isPinOpen ? tileSpace : pinTiles) + (pinCount > 0 ? Self.pinGap : 0) + agentsWidth
            + (tabCount > 0 ? Self.tabsMinimum : 0)
        openWidth = min(minimum, max(0, room - others))
        let pinsWidth = isPinOpen ? tileSpace + openWidth : pinTiles
        pins = pinCount > 0 ? 0...max(0, min(room, pinsWidth)) : nil
        let start = pins.map { min(room, $0.upperBound + Self.pinGap) } ?? 0
        let spacing = CGFloat(max(0, tabCount - 1)) * OrbitTabStripLayout.spacing
        tabs = BrowserToolbarState.stripSpan(
            in: start...room, around: center,
            most: CGFloat(tabCount) * tabWidth + spacing + agentsWidth + (isAgentOpen ? openWidth : 0))
    }
}
