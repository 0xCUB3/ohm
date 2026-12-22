import Foundation

/// A Space's colors as the color well picks them and the sidebar, ohm and
/// icon draw them: each one color, or a gradient of its kind toward its
/// angle. A Space is two wells, Background and Accent, the palette's first
/// two colors, each running on into the further colors its own gradient
/// keeps, which builds before gradients ignore, drawing the first. Its third
/// color, Pattern, is a shade of Background until a sidebar pattern shows it.
/// A Space from before the wells may draw its colors as one gradient, or give
/// its icon a color of its own.
extension SpaceBranding {
    // MARK: - Static Variables

    /// A slot's gradient that adds no color.
    static let plainGradient = BrandGradient(colors: ColorPalette(colors: []), kind: nil, angle: 0)

    // MARK: - Actions - Gradients

    /// `base` running into `gradient`'s colors, or plain without one.
    static func fill(_ base: BrandColor, into gradient: BrandGradient?) -> OhmColorFill {
        guard let gradient, !gradient.colors.colors.isEmpty else { return OhmColorFill(base) }
        return OhmColorFill(
            [base] + gradient.colors.colors, kind: OhmGradientKind(gradient.kind), degrees: gradient.angle)
    }

    /// `gradients` with the gradient `fill` makes at `slot`, or nil when every
    /// slot is plain.
    static func gradients(_ gradients: PaletteGradients?, setting fill: OhmColorFill, at slot: Int)
        -> PaletteGradients?
    {
        var slots = gradients?.slots ?? []
        while slots.count <= slot { slots.append(plainGradient) }
        slots[slot] = gradient(after: fill) ?? plainGradient
        return slots.allSatisfy { $0.colors.colors.isEmpty } ? nil : PaletteGradients(slots: slots)
    }

    /// The gradient `fill`'s colors after its first make, or nil for one color.
    static func gradient(after fill: OhmColorFill) -> BrandGradient? {
        guard fill.isGradient else { return nil }
        return BrandGradient(
            colors: ColorPalette(colors: Array(fill.colors.dropFirst())), kind: fill.kind.stored, angle: fill.degrees)
    }
}
