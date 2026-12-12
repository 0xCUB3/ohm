import CoreGraphics

/// The tile the banners lie on, for a light or a dark Dock: the palettes'
/// cream, whose banners cast shadows in their own colors, or the system's
/// near-black, where every shadow is black.
struct BrowserMacCustomAppIconTile {
    // MARK: - Static Variables

    static let light = BrowserMacCustomAppIconTile(
        top: CGColor(srgbRed: 0.98, green: 0.965, blue: 0.93, alpha: 1),
        bottom: CGColor(srgbRed: 0.93, green: 0.905, blue: 0.85, alpha: 1), rim: 0.7, castsColoredShadows: true)
    static let dark = BrowserMacCustomAppIconTile(
        top: CGColor(srgbRed: 0.17, green: 0.17, blue: 0.18, alpha: 1),
        bottom: CGColor(srgbRed: 0.07, green: 0.07, blue: 0.08, alpha: 1), rim: 0.14, castsColoredShadows: false)

    // MARK: - Variables

    /// The tile's color at its top and at its bottom.
    let top: CGColor
    let bottom: CGColor
    /// How bright the tile's rim is.
    let rim: CGFloat
    let castsColoredShadows: Bool

    // MARK: - Actions - Drawing

    /// The shadow a banner in `color` casts on the tile.
    func bannerShadow(under color: CGColor) -> CGColor {
        let opacity = BrowserMacCustomAppIconTileMetrics.bannerShadowOpacity
        return castsColoredShadows ? color.copy(alpha: opacity) ?? color : CGColor(gray: 0, alpha: opacity)
    }
}

/// The tile's measures.
private enum BrowserMacCustomAppIconTileMetrics {
    /// The banners' shadows, at the half opacity of the palettes' layers.
    static let bannerShadowOpacity: CGFloat = 0.5
}
