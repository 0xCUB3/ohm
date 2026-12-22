import Foundation

/// A house as the starting point of a Space's look: a template, which is a
/// full set of icon and colors, or a ohm the Space wears as its icon in its
/// own colors.
extension SpaceHouse {
    /// `branding` starting over from the house as a template: its colors,
    /// texture and sidebar, and its ohm as the icon, as the core applies
    /// it. A core that cannot answer keeps the look as it is.
    func applying(to branding: SpaceBranding) -> SpaceBranding {
        (try? OhmKernel.answer(ApplyHouse(branding: branding, house: self)))?.branding ?? branding
    }
}
