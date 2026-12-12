namespace OhmKernel.Contracts;

/// The border drawn around a ohm. Plate-following borders declare their rings here; procedural borders
/// (seal, laurel, sunburst, beaded) are computed through the generated visitor using the shared measures here.
[HasVisitor]
public sealed class OhmTrim {
    #region Types

    /// Each platform draws each border, so its renderer switches over the kind.
    public enum Kinds { None, Shield, Line, DoubleLine, Laurel, Sunburst, DoubleRing, Seal, Beaded }

    #endregion

    #region Static Variables

    /// The base border stroke width as a fraction of the icon size.
    public const double LineWidthFraction = 0.032;

    /// The narrowest base border stroke, in points.
    public const double MinimumLineWidth = 0.75;

    /// The seal border's scale relative to the plate.
    public const double SealScale = 1.14;

    /// The seal border's multiplier on the base line width.
    public const double SealWeightMultiplier = 0.8;

    /// The fewest scallops a seal border draws.
    public const int MinimumSealDetail = 8;

    /// The laurel wreath's height as a fraction of the icon size.
    public const double LaurelHeightFraction = 0.5;

    /// The horizontal gap between the two laurel branches as a fraction of the icon size.
    public const double LaurelGapFraction = 0.26;

    /// The trim weight above which the laurel draws heavier.
    public const double LaurelBoldThreshold = 1.3;

    /// The fewest rays or bead pairs a counted border draws.
    public const int MinimumDetail = 6;

    /// Where sunburst rays begin, as a fraction of the icon size.
    public const double SunburstInnerRadius = 0.41;

    /// Where sunburst ray tips reach, as a fraction of the icon size.
    public const double SunburstOuterRadius = 0.5;

    /// A sunburst ray's base thickness as a fraction of the gap between rays.
    public const double SunburstThicknessFraction = 0.35;

    /// The widest a sunburst ray's base can spread as a fraction of the step between rays.
    public const double SunburstMaxSpread = 0.45;

    /// The beaded border's ring radius as a fraction of the icon size.
    public const double BeadedRingRadius = 0.455;

    /// One bead's radius as a fraction of the icon size.
    public const double BeadRadiusFraction = 0.018;

    /// No border around the plate.
    public static readonly OhmTrim None = new(kind: Kinds.None, name: "none", title: "None",
        drawnSince: OhmVocabulary.Baseline);

    /// A bold single outline following the plate's shape.
    public static readonly OhmTrim Shield = new(kind: Kinds.Shield, name: "shield", title: "Shield",
        drawnSince: OhmVocabulary.Baseline, rings: [new(Scale: 1.12, WeightMultiplier: 1.15)]);

    /// A fine single outline following the plate's shape.
    public static readonly OhmTrim Line = new(kind: Kinds.Line, name: "line", title: "Line",
        drawnSince: OhmVocabulary.Studio, rings: [new(Scale: 1.1, WeightMultiplier: 0.8)]);

    /// Two concentric outlines following the plate's shape.
    public static readonly OhmTrim DoubleLine = new(kind: Kinds.DoubleLine, name: "doubleLine", title: "Double Line",
        drawnSince: OhmVocabulary.Studio,
        rings: [new(Scale: 1.09, WeightMultiplier: 0.8), new(Scale: 1.2, WeightMultiplier: 0.6)]);

    /// A pair of laurel branches framing the plate.
    public static readonly OhmTrim Laurel = new(kind: Kinds.Laurel, name: "laurel", title: "Laurel",
        drawnSince: OhmVocabulary.Baseline);

    /// Triangular rays radiating around the plate.
    public static readonly OhmTrim Sunburst = new(kind: Kinds.Sunburst, name: "sunburst", title: "Sunburst",
        drawnSince: OhmVocabulary.Baseline, isCounted: true);

    /// Two concentric rings following the plate's shape.
    public static readonly OhmTrim DoubleRing = new(kind: Kinds.DoubleRing, name: "doubleRing", title: "Double Ring",
        drawnSince: OhmVocabulary.Baseline,
        rings: [new(Scale: 1.09, WeightMultiplier: 0.8), new(Scale: 1.2, WeightMultiplier: 0.6)]);

    /// A scalloped seal outline framing the plate.
    public static readonly OhmTrim Seal = new(kind: Kinds.Seal, name: "seal", title: "Seal",
        drawnSince: OhmVocabulary.Baseline);

    /// A ring of circular beads surrounding the plate.
    public static readonly OhmTrim Beaded = new(kind: Kinds.Beaded, name: "beaded", title: "Beaded",
        drawnSince: OhmVocabulary.Studio, isCounted: true);

    /// Every trim, in wire tag order.
    public static IReadOnlyList<OhmTrim> All { get; } = [None, Shield, Line, DoubleLine, Laurel, Sunburst, DoubleRing, Seal, Beaded];

    /// The borders More Customization offers, in the order its gallery shows them, as the Mac's `OhmTrim.offered`.
    internal static IReadOnlyList<OhmTrim> Offered { get; } = [None, Line, DoubleLine, Laurel, Sunburst, DoubleRing, Beaded];

    #endregion

    #region Variables

    /// The member case tag for this border.
    public Kinds Kind { get; }

    /// The stored and wire name of this border.
    public string Name { get; }

    /// The border's name in the gallery.
    [Localized]
    public string Title { get; }

    /// The first vocabulary that draws the border.
    public OhmVocabulary DrawnSince { get; }

    /// Whether the border is made of repeated elements, and so reads the ohm's trim detail.
    public bool IsCounted { get; }

    /// The plate-following rings this border draws, empty for borders that do not stroke the plate's outline.
    public IReadOnlyList<OhmTrimRing> Rings { get; }

    #endregion

    #region Constructors

    private OhmTrim(Kinds kind, string name, string title, OhmVocabulary drawnSince, bool isCounted = false,
        IReadOnlyList<OhmTrimRing>? rings = null) {
        Kind = kind;
        Name = name;
        Title = title;
        DrawnSince = drawnSince;
        IsCounted = isCounted;
        Rings = rings ?? [];
    }

    #endregion

    #region Actions - Lookup

    /// The trim with stored name `name`, or null if none matches.
    public static OhmTrim? Named(string? name) => All.FirstOrDefault(trim => trim.Name == name);

    #endregion
}
