import Foundation

/// The text tone a palette reads best under, measured with APCA, the
/// perceptual contrast method WCAG 3 takes up: each color as the sidebar
/// draws it, at the look's strength over the window's own background and
/// beneath the readability fade, which darkens the colors under light text
/// and lightens them under dark text, and the tone whose weakest contrast
/// across the palette is the strongest.
extension ColorPalette {
    // MARK: - Actions - Contrast

    /// A color channel as the sidebar draws it: at `strength` over the
    /// window's `base`, then faded by the readability fade's `overlay`
    /// toward `toward`, black under light text and white under dark.
    private static func rendered(
        _ channel: Double, over base: Double, strength: Double, overlay: Double, toward: Double
    ) -> Double {
        (channel * strength + base * (1 - strength)) * (1 - overlay) + toward * overlay
    }
}
