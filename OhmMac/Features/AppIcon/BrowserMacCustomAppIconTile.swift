import CoreGraphics

/// The two grounds in Ohm.icon, also used by the Dock plug-in.
struct BrowserMacCustomAppIconTile {
    // MARK: - Static Variables

    static let light = BrowserMacCustomAppIconTile(
        top: CGColor(srgbRed: 1, green: 0.996, blue: 0.976, alpha: 1),
        bottom: CGColor(srgbRed: 0.922, green: 0.906, blue: 0.89, alpha: 1), rim: 0.7, castsColoredShadows: true)
    static let dark = BrowserMacCustomAppIconTile(
        top: CGColor(srgbRed: 0.192, green: 0.184, blue: 0.192, alpha: 1),
        bottom: CGColor(srgbRed: 0.071, green: 0.067, blue: 0.075, alpha: 1), rim: 0.14, castsColoredShadows: false)

    // MARK: - Variables

    /// The tile's color at its top and at its bottom.
    let top: CGColor
    let bottom: CGColor
    /// How bright the tile's rim is.
    let rim: CGFloat
    let castsColoredShadows: Bool

    // MARK: - Actions - Drawing

    func shadow(under color: CGColor) -> CGColor {
        if castsColoredShadows, let shadow = color.copy(alpha: 0.35) { return shadow }
        return CGColor(gray: 0, alpha: 0.4)
    }
}
