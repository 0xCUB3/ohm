namespace OhmKernel.Contracts;

/// How a Space's banner arranges its colors. Fixed patterns declare their rectangular and polygonal regions in the
/// unit box (0 to 1 on both axes); tiled patterns (stripes, checkered, lozenges) depend on the banner's pixel dimensions
/// and run through the generated visitor using the shared tiling measures declared here.
[HasVisitor]
public sealed class SpaceBannerPattern {
    #region Types

    /// Each platform draws each pattern, so its renderer switches over the kind.
    public enum Kinds { Solid, Split, Bands, Diagonal, Chevron, Quartered, Stripes, Checkered, Lozenges }

    #endregion

    #region Static Variables

    /// The narrowest tile cell in points for tiled banner patterns.
    public const double MinimumCellSize = 16;

    /// How many tile cells fit across the banner's width before clamping to the minimum cell size.
    public const double CellsAcrossWidth = 5;

    /// The maximum number of tiled rows or columns drawn across a banner.
    public const int MaximumGridExtent = 200;

    /// The opacity of each tiled cell overlaid on the base fill.
    public const double TileOpacity = 0.35;

    /// The minimum banner strength applied when reduced transparency is enabled.
    public const double ReducedTransparencyMinimumStrength = 0.85;

    /// The minimum readability fade applied when reduced transparency is enabled.
    public const double ReducedTransparencyMinimumFade = 0.42;

    /// The fraction of the configured readability fade applied as the banner veil.
    public const double ReadabilityFadeFactor = 0.55;

    /// The additional readability fade added when increased contrast is enabled.
    public const double IncreasedContrastFadeBonus = 0.1;

    /// The maximum readability veil opacity over a banner.
    public const double MaximumReadabilityFade = 0.7;

    /// How strongly full texture grain lies over a banner.
    public const double FullGrainOpacity = 0.38;

    private static readonly IReadOnlyList<BannerRectRegion> BaseRect = [
        new(X: 0, Y: 0, Width: 1, Height: 1, ColorSlot: 0, UsesOwnFillBox: false)
    ];

    /// A single solid fill across the whole banner.
    public static readonly SpaceBannerPattern Solid = new(kind: Kinds.Solid, name: "solid", title: "Solid",
        drawnSince: OhmVocabulary.Baseline, rects: BaseRect);

    /// Two vertical halves, each painted with its own fill box.
    public static readonly SpaceBannerPattern Split = new(kind: Kinds.Split, name: "split", title: "Split",
        drawnSince: OhmVocabulary.Baseline,
        rects: [
            new(X: 0, Y: 0, Width: 0.5, Height: 1, ColorSlot: 0, UsesOwnFillBox: true),
            new(X: 0.5, Y: 0, Width: 0.5, Height: 1, ColorSlot: 1, UsesOwnFillBox: true)
        ]);

    /// Three horizontal bands, each painted with its own fill box.
    public static readonly SpaceBannerPattern Bands = new(kind: Kinds.Bands, name: "bands", title: "Bands",
        drawnSince: OhmVocabulary.Baseline,
        rects: [
            new(X: 0, Y: 0, Width: 1, Height: 1.0 / 3, ColorSlot: 0, UsesOwnFillBox: true),
            new(X: 0, Y: 1.0 / 3, Width: 1, Height: 1.0 / 3, ColorSlot: 1, UsesOwnFillBox: true),
            new(X: 0, Y: 2.0 / 3, Width: 1, Height: 1.0 / 3, ColorSlot: 2, UsesOwnFillBox: true)
        ]);

    /// A diagonal sash and lower wedge laid over the base fill.
    public static readonly SpaceBannerPattern Diagonal = new(kind: Kinds.Diagonal, name: "diagonal", title: "Diagonal",
        drawnSince: OhmVocabulary.Baseline, rects: BaseRect,
        polygons: [
            new(Points: [new(X: 0, Y: 0.5), new(X: 1, Y: 0.34), new(X: 1, Y: 0.5), new(X: 0, Y: 0.68)], ColorSlot: 1),
            new(Points: [new(X: 0, Y: 0.68), new(X: 1, Y: 0.5), new(X: 1, Y: 1), new(X: 0, Y: 1)], ColorSlot: 2)
        ]);

    /// A downward chevron band and lower field laid over the base fill.
    public static readonly SpaceBannerPattern Chevron = new(kind: Kinds.Chevron, name: "chevron", title: "Chevron",
        drawnSince: OhmVocabulary.Baseline, rects: BaseRect,
        polygons: [
            new(Points: [
                new(X: 0, Y: 0.42), new(X: 0.5, Y: 0.58), new(X: 1, Y: 0.42),
                new(X: 1, Y: 0.62), new(X: 0.5, Y: 0.78), new(X: 0, Y: 0.62)
            ], ColorSlot: 1),
            new(Points: [
                new(X: 0, Y: 0.62), new(X: 0.5, Y: 0.78), new(X: 1, Y: 0.62),
                new(X: 1, Y: 1), new(X: 0, Y: 1)
            ], ColorSlot: 2)
        ]);

    /// Four quarters, upper-right wearing the second fill and lower-left wearing the third over the base.
    public static readonly SpaceBannerPattern Quartered = new(kind: Kinds.Quartered, name: "quartered", title: "Quartered",
        drawnSince: OhmVocabulary.Baseline,
        rects: [
            new(X: 0, Y: 0, Width: 1, Height: 1, ColorSlot: 0, UsesOwnFillBox: false),
            new(X: 0.5, Y: 0, Width: 0.5, Height: 0.5, ColorSlot: 1, UsesOwnFillBox: false),
            new(X: 0, Y: 0.5, Width: 0.5, Height: 0.5, ColorSlot: 2, UsesOwnFillBox: false)
        ]);

    /// Tiled vertical translucent columns over the base fill.
    public static readonly SpaceBannerPattern Stripes = new(kind: Kinds.Stripes, name: "stripes", title: "Stripes",
        drawnSince: OhmVocabulary.Customization, rects: BaseRect, isTiled: true);

    /// Tiled alternating translucent squares over the base fill.
    public static readonly SpaceBannerPattern Checkered = new(kind: Kinds.Checkered, name: "checkered", title: "Checkered",
        drawnSince: OhmVocabulary.Customization, rects: BaseRect, isTiled: true);

    /// Tiled alternating translucent diamonds over the base fill.
    public static readonly SpaceBannerPattern Lozenges = new(kind: Kinds.Lozenges, name: "lozenges", title: "Lozenges",
        drawnSince: OhmVocabulary.Customization, rects: BaseRect, isTiled: true);

    /// Every banner pattern, in wire tag order.
    public static IReadOnlyList<SpaceBannerPattern> All { get; } =
        [Solid, Split, Bands, Diagonal, Chevron, Quartered, Stripes, Checkered, Lozenges];

    #endregion

    #region Variables

    /// The member case tag for this banner pattern.
    public Kinds Kind { get; }

    /// The stored and wire name of this banner pattern.
    public string Name { get; }

    /// The term's name in the Studio.
    [Localized]
    public string Title { get; }

    /// The first vocabulary that draws it.
    public OhmVocabulary DrawnSince { get; }

    /// Whether the pattern overlays a pixel-sized tile grid computed from the banner's dimensions.
    public bool IsTiled { get; }

    /// Rectangular regions in the unit box (0 to 1 on both axes), drawn in order.
    public IReadOnlyList<BannerRectRegion> Rects { get; }

    /// Polygonal regions in the unit box (0 to 1 on both axes), drawn in order after `Rects`.
    public IReadOnlyList<BannerPolygonRegion> Polygons { get; }

    #endregion

    #region Constructors

    private SpaceBannerPattern(Kinds kind, string name, string title, OhmVocabulary drawnSince,
        IReadOnlyList<BannerRectRegion> rects, IReadOnlyList<BannerPolygonRegion>? polygons = null, bool isTiled = false) {
        Kind = kind;
        Name = name;
        Title = title;
        DrawnSince = drawnSince;
        Rects = rects;
        Polygons = polygons ?? [];
        IsTiled = isTiled;
    }

    #endregion

    #region Actions - Lookup

    /// The banner pattern with stored name `name`, or null if none matches.
    public static SpaceBannerPattern? Named(string? name) => All.FirstOrDefault(bannerPattern => bannerPattern.Name == name);

    #endregion
}
