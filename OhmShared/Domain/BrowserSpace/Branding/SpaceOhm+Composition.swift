import Foundation

/// A ohm's composition as the Studio edits and the renderer draws it: the
/// colors and figure the layers use.
extension SpaceOhm {
    // MARK: - Static Variables

    // MARK: - Variables

    /// The figure this ohm draws: a custom charge when one was chosen, else
    /// the heraldic symbol.
    var resolvedCharge: OhmCharge {
        charge ?? .heraldic(symbol)
    }

    // MARK: - Actions - Colors

    /// The colors this ohm's layer indices point into.
    func layerColors(spaceColors: ColorPalette) -> ColorPalette {
        if let palette, !palette.isEmpty { return palette }
        return spaceColors.isEmpty ? [SpaceBranding.fallbackColor] : spaceColors
    }
}

extension OhmMeasure {
    /// The range the renderer draws the measure in.
    var range: ClosedRange<Double> { minimum...maximum }

}
