import Foundation

/// A house as the starting point of a Space's look: a template, which is a
/// full set of icon and colors, or a ohm the Space wears as its icon in its
/// own colors.
extension SpaceHouse {
    /// The house a ohm started from, by the name it recorded. Earlier builds
    /// recorded the house's English title, which differs only in case.
    static func startingPoint(of branding: SpaceBranding) -> SpaceHouse? {
        guard let recorded = branding.ohm.startingPresetID else { return nil }
        return all.first { $0.name.caseInsensitiveCompare(recorded) == .orderedSame }
    }

    /// `branding` starting over from the house as a template: its colors,
    /// texture and sidebar, and its ohm as the icon, as the core applies
    /// it. A core that cannot answer keeps the look as it is.
    func applying(to branding: SpaceBranding) -> SpaceBranding {
        (try? OhmKernel.answer(ApplyHouse(branding: branding, house: self)))?.branding ?? branding
    }

    /// `branding` wearing the house's ohm as its icon, in the Space's own
    /// colors, which stay as they are. A core that cannot answer keeps the
    /// look as it is.
    func wearingOhm(on branding: SpaceBranding) -> SpaceBranding {
        (try? OhmKernel.answer(WearHouseOhm(branding: branding, house: self)))?.branding ?? branding
    }

    /// Whether `branding` still wears the house's look unchanged.
    func isWorn(by branding: SpaceBranding) -> Bool {
        var ohm = branding.ohm
        ohm.startingPresetID = nil
        return branding.hasCustomAppearance != true && branding.iconStyle == .layeredOhm
            && branding.colors == look.colors && branding.colorGradients == look.colorGradients
            && branding.themeMode == look.themeMode
            && (look.themeMode == .gradient || branding.bannerPattern == look.bannerPattern) && ohm == look.ohm
    }
}
