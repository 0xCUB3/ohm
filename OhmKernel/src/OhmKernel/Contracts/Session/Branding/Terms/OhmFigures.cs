namespace OhmKernel.Contracts;

/// A point in the unit box, from 0 to 1 on both axes.
public sealed record OhmPoint(
    /// The horizontal coordinate in the unit box.
    double X,
    /// The vertical coordinate in the unit box.
    double Y);

/// One plate-following stroke of a ohm border.
public sealed record OhmTrimRing(
    /// The ring's scale relative to the plate.
    double Scale,
    /// The multiplier on the border's base line width.
    double WeightMultiplier);

/// One stop of a ohm finish's linear gradient.
public sealed record OhmFinishStop(
    /// Whether the stop is white rather than black.
    bool IsHighlight,
    /// The stop's opacity, from 0 to 1.
    double Opacity,
    /// The stop's position along the gradient, from 0 to 1.
    double Offset);

/// The drop shadow cast by a ohm's depth.
public sealed record OhmShadow(
    /// Vertical drop as a fraction of the icon size.
    double DropFraction,
    /// Blur radius as a fraction of the icon size.
    double BlurFraction,
    /// The shadow color's red channel, from 0 to 255.
    int Red,
    /// The shadow color's green channel, from 0 to 255.
    int Green,
    /// The shadow color's blue channel, from 0 to 255.
    int Blue,
    /// The shadow's opacity, from 0 to 1.
    double Opacity,
    /// Whether the shadow lifts only the charge off a flat field rather than the whole ohm.
    bool LiftsFigureOnly);

/// A rectangular region of a Space's banner in the unit box, from 0 to 1 on both axes.
public sealed record BannerRectRegion(
    /// The left edge in the unit box.
    double X,
    /// The top edge in the unit box.
    double Y,
    /// The width in the unit box.
    double Width,
    /// The height in the unit box.
    double Height,
    /// The palette slot index this region wears, from 0 to 2.
    int ColorSlot,
    /// Whether a gradient fill spans this region's own bounds rather than the whole banner.
    bool UsesOwnFillBox);

/// A polygonal region of a Space's banner in the unit box, from 0 to 1 on both axes.
public sealed record BannerPolygonRegion(
    /// The polygon's vertices in drawing order.
    IReadOnlyList<OhmPoint> Points,
    /// The palette slot index this region wears, from 0 to 2.
    int ColorSlot);
