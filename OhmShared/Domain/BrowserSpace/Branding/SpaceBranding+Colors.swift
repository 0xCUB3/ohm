import Foundation

/// The colors a Space's look draws with, by the part each plays, and the
/// core's branding rules applied to a look being edited.
extension SpaceBranding {
    // MARK: - Static Variables

    /// The color a Space whose palette is empty, or a view with no Space,
    /// draws with.
    static let fallbackColor = BrandColor.indigo

    // MARK: - Variables

    var backgroundColor: BrandColor {
        color(for: .background) ?? Self.fallbackColor
    }

    // MARK: - Actions - Colors

    func color(for role: BrowserSpaceBrandColorRole) -> BrandColor? {
        colors.indices.contains(role.slot) ? colors[role.slot] : nil
    }

    // MARK: - Actions - Normalizing

    /// This look with the core's branding rules applied, announcing the
    /// readability and rendering vocabulary it needs, as a Space keeps it. A
    /// core that cannot answer keeps the look as it is.
    func normalized() -> SpaceBranding {
        (try? OhmKernel.answer(NormalizeBranding(branding: self)))?.branding ?? self
    }
}
