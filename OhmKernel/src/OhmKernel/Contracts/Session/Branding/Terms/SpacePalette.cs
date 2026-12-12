namespace OhmKernel.Contracts;

/// A palette a Space can take in one tap, as the Mac's `BrowserSpacePalette`: a Background, a
/// gradient of colors at one lightness turned a little round the wheel, and an Accent set well off it, so
/// the ohm and highlights read. Ohm's own look comes first, then three families: light pastels, clear
/// brights and deep tones. Taking one keeps the Space's ohm, which then wears the Space's colors.
public sealed class SpacePalette {
    #region Static Variables

    /// Where a palette's Background runs unless it says: top to bottom.
    private const double DownDegrees = 90;

    /// Ohm's own look, the colors of the Ohm house: ink washing into sky toward the foot, with a
    /// butter Accent.
    public static readonly SpacePalette Ohm = new("ohm", "Ohm",
        [Tincture.OhmInk.Color, Tincture.OhmDusk.Color, Tincture.OhmSky.Color],
        [Tincture.OhmButter.Color], degrees: 75);

    /// A light pastel blossom.
    public static readonly SpacePalette Blossom = new("blossom", "Blossom",
        [new(0.997, 0.814, 0.864), new(1.000, 0.846, 0.778)],
        [new(0.779, 0.382, 0.455)]);

    /// A light pastel lagoon.
    public static readonly SpacePalette Lagoon = new("lagoon", "Lagoon",
        [new(0.752, 0.929, 0.876), new(0.730, 0.904, 0.962)],
        [new(0.000, 0.537, 0.628)]);

    /// A light pastel lilac.
    public static readonly SpacePalette Lilac = new("lilac", "Lilac",
        [new(0.876, 0.831, 0.971), new(0.799, 0.876, 1.000)],
        [new(0.504, 0.409, 0.747)]);

    /// A light pastel linen.
    public static readonly SpacePalette Linen = new("linen", "Linen",
        [new(0.965, 0.899, 0.811), new(0.991, 0.866, 0.812)],
        [new(0.749, 0.433, 0.244)], texture: 0.5);

    /// A clear, bright sunset.
    public static readonly SpacePalette Sunset = new("sunset", "Sunset",
        [new(0.963, 0.533, 0.425), new(0.953, 0.682, 0.346)],
        [new(1.000, 0.970, 0.922)], texture: 0.2);

    /// A clear, bright ocean.
    public static readonly SpacePalette Ocean = new("ocean", "Ocean",
        [new(0.207, 0.609, 0.852), new(0.211, 0.729, 0.729)],
        [new(0.874, 0.987, 0.992)]);

    /// A clear, bright orchid.
    public static readonly SpacePalette Orchid = new("orchid", "Orchid",
        [new(0.648, 0.390, 0.821), new(0.873, 0.415, 0.651)],
        [new(1.000, 0.940, 0.992)]);

    /// A clear, bright citrus.
    public static readonly SpacePalette Citrus = new("citrus", "Citrus",
        [new(0.707, 0.860, 0.406), new(0.930, 0.853, 0.387)],
        [new(0.205, 0.386, 0.164)]);

    /// A deep midnight.
    public static readonly SpacePalette Midnight = new("midnight", "Midnight",
        [new(0.092, 0.152, 0.295), new(0.211, 0.169, 0.375)],
        [new(0.705, 0.834, 0.971)], texture: 0.2);

    /// A deep forest.
    public static readonly SpacePalette Forest = new("forest", "Forest",
        [new(0.038, 0.215, 0.138), new(0.000, 0.268, 0.257)],
        [new(0.727, 0.866, 0.696)], texture: 0.25);

    /// A deep ember.
    public static readonly SpacePalette Ember = new("ember", "Ember",
        [new(0.321, 0.083, 0.102), new(0.434, 0.104, 0.050)],
        [new(0.954, 0.786, 0.595)], texture: 0.35);

    /// A deep plum.
    public static readonly SpacePalette Plum = new("plum", "Plum",
        [new(0.253, 0.102, 0.243), new(0.249, 0.168, 0.372)],
        [new(0.923, 0.801, 0.908)]);

    public static IReadOnlyList<SpacePalette> All { get; } =
        [Ohm, Blossom, Lagoon, Lilac, Linen, Sunset, Ocean, Orchid, Citrus, Midnight, Forest, Ember, Plum];

    #endregion

    #region Variables

    public string Name { get; }

    /// The palette's name in the picker.
    [Localized]
    public string Title { get; }

    /// The Background's colors, running toward <see cref="Degrees"/>.
    public IReadOnlyList<BrandColor> Background { get; }

    /// The Accent's colors.
    public IReadOnlyList<BrandColor> Accent { get; }

    /// Where the Background runs: 0 left to right, 90 top to bottom.
    public double Degrees { get; }

    /// How strongly grain lies over the Background, for a palette whose colors have a material.
    public double Texture { get; }

    /// The Background as a fill.
    internal ColorFill BackgroundFill => new(Background, SpaceGradientKind.Linear, Degrees);

    /// The Accent as a fill.
    internal ColorFill AccentFill => new(Accent, SpaceGradientKind.Linear, DownDegrees);

    #endregion

    #region Constructors

    private SpacePalette(string name, string title, IReadOnlyList<BrandColor> background, IReadOnlyList<BrandColor> accent,
        double degrees = DownDegrees, double texture = 0) {
        Name = name;
        Title = title;
        Background = background;
        Accent = accent;
        Degrees = degrees;
        Texture = texture;
    }

    #endregion

    #region Actions - Lookup

    public static SpacePalette? Named(string? name) => All.FirstOrDefault(palette => palette.Name == name);

    #endregion

    #region Actions - Looks

    /// Whether `branding` wears this palette's colors, as the Mac's `BrowserSpacePalette.isWorn(by:)`.
    internal bool IsWorn(SpaceBranding branding) {
        ArgumentNullException.ThrowIfNull(branding);
        return Same(branding.BackgroundFill.Colors, Background) && Same(branding.AccentFill.Colors, Accent);
    }

    /// `branding` in this palette's colors and texture, keeping its ohm, which wears the Space's colors,
    /// as the Mac's `BrowserSpacePalette.applying(to:)`.
    internal SpaceBranding Applying(SpaceBranding branding) {
        ArgumentNullException.ThrowIfNull(branding);
        var look = branding.FollowingSpaceColors().WithBackgroundFill(BackgroundFill).WithAccentFill(AccentFill) with {
            TextureStrength = Texture,
            HasCustomAppearance = true
        };
        return SpaceBranding.Normalized(look);
    }

    private static bool Same(IReadOnlyList<BrandColor> colors, IReadOnlyList<BrandColor> others) =>
        colors.Count == others.Count && colors.Zip(others).All(pair => pair.First.Matches(pair.Second));

    #endregion
}
