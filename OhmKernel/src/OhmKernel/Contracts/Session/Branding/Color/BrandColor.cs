namespace OhmKernel.Contracts;

/// A color a person chose for a Space, folder or split. Components run 0 through 1.
public sealed record BrandColor(double Red, double Green, double Blue, double Alpha = 1) {
    #region Static Variables

    /// How bright a fully dimmed color draws, from its darkest to its
    /// brightest: a charcoal base tinted with its hue, as the Mac's
    /// `BrandColor.dimmed(by:)`.
    private const double DimmedDarkest = 0.08;
    private const double DimmedBrightest = 0.12;

    /// How much of a color's saturation stays once it is fully dimmed.
    private const double DimmedSaturation = 0.8;

    /// How far apart two colors' components may be and still look the same,
    /// allowing for rounding. A platform reads it to mark the swatch a color
    /// already wears, as the Mac's color popover marks its spectrum.
    public const double MatchTolerance = 0.004;

    #endregion

    #region Variables

    /// The color as the eye measures it, in OKLCH.
    internal PerceptualColor Perceived => new(this);

    /// How luminous the color is, as WCAG contrast measures it.
    internal double WcagLuminance =>
        0.2126 * PerceptualColor.Linear(Red) + 0.7152 * PerceptualColor.Linear(Green) + 0.0722 * PerceptualColor.Linear(Blue);

    /// How light the color looks over its encoded channels, from 0 for black to 1 for white, as the Mac's
    /// `BrandColor.luminance`, which Shuffle sorts tinctures by.
    internal double EncodedLuminance => 0.2126 * Red + 0.7152 * Green + 0.0722 * Blue;

    /// The tone that reads best over this one solid color.
    internal SpaceTextTone TextTone => new ColorPalette([this]).TextTone(strength: 1, readabilityFade: 0, window: SpaceTextTone.Light);

    #endregion

    #region Actions - Making

    /// A color as a color picker or the system gives it, each component kept
    /// within 0 through 1, and one that is not a number taken as 0.
    internal static BrandColor Clamping(double red, double green, double blue, double alpha = 1) =>
        new(Unit(red), Unit(green), Unit(blue), Unit(alpha));

    private static double Unit(double value) => double.IsFinite(value) ? Math.Clamp(value, 0, 1) : 0;

    #endregion

    #region Actions - Contrast

    /// The WCAG contrast between two luminances.
    internal static double Contrast(double first, double second) => (Math.Max(first, second) + 0.05) / (Math.Min(first, second) + 0.05);

    #endregion

    #region Actions - Dimming

    /// This color dimmed `amount` of the way, from 0 to 1, toward a charcoal
    /// tint of itself: the same hue, slightly less saturated, darkened toward
    /// black, so a light color turns dark and a dark one stays as dark as it is.
    internal BrandColor Dimmed(double amount) {
        double highest = Math.Max(Math.Max(Red, Green), Blue);
        double lowest = Math.Min(Math.Min(Red, Green), Blue);
        double brightness = Math.Min(highest, DimmedDarkest + (DimmedBrightest - DimmedDarkest) * highest);
        double saturation = highest > 0 ? (highest - lowest) / highest * DimmedSaturation : 0;
        double spread = highest - lowest;
        double Channel(double value) {
            double distance = spread > 0 ? (highest - value) / spread : 0;
            return value + (brightness * (1 - saturation * distance) - value) * amount;
        }
        return Clamping(Channel(Red), Channel(Green), Channel(Blue), Alpha);
    }

    #endregion

    #region Actions - Comparing

    /// Whether this color and `other` look the same, allowing for rounding.
    internal bool Matches(BrandColor other) {
        ArgumentNullException.ThrowIfNull(other);
        return Math.Abs(Red - other.Red) < MatchTolerance && Math.Abs(Green - other.Green) < MatchTolerance
            && Math.Abs(Blue - other.Blue) < MatchTolerance;
    }

    #endregion
}
