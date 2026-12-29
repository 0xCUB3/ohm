namespace OhmKernel.Contracts;

/// The accent a Space was made with: the house look a new Space of the accent
/// wears, the look a Space stored before branding existed wears, and the
/// swatch a color from elsewhere is matched against.
///
/// The stored session and synced Space records spell an accent as its `Name`,
/// so a name never changes. An accent travels as its index in `All`, so `All`
/// is append-only.
public sealed class SpaceAccent {
    #region Static Variables

    /// Ohm, the look a first Space wears.
    public static readonly SpaceAccent Indigo = new(name: "indigo",
        legacyColors: [Tincture.Ink, Tincture.Ocean, Tincture.Gold], house: SpaceHouse.Ohm.Look, swatch: Tincture.Indigo.Color);
    /// Sun.
    public static readonly SpaceAccent Orange = new(name: "orange",
        legacyColors: [Tincture.Ember, Tincture.Gold, Tincture.Ocean], house: SpaceHouse.Sun.Look, swatch: Tincture.Ember.Color);
    /// Meadow.
    public static readonly SpaceAccent Teal = new(name: "teal",
        legacyColors: [Tincture.Teal, Tincture.Ocean, Tincture.Sand], house: SpaceHouse.Meadow.Look, swatch: Tincture.Teal.Color);
    /// Lion.
    public static readonly SpaceAccent Rose = new(name: "rose",
        legacyColors: [Tincture.Rose, Tincture.Indigo, Tincture.Sand], house: SpaceHouse.Lion.Look, swatch: Tincture.Rose.Color);
    /// River.
    public static readonly SpaceAccent Blue = new(name: "blue",
        legacyColors: [Tincture.RiverNavy, Tincture.RiverAzure, Tincture.RiverArgent], house: SpaceHouse.River.Look,
        swatch: Tincture.RiverAzure.Color);
    /// Grove.
    public static readonly SpaceAccent Green = new(name: "green",
        legacyColors: [Tincture.GroveDeep, Tincture.GroveMoss, Tincture.OhmSage], house: SpaceHouse.Grove.Look,
        swatch: Tincture.MeadowVert.Color);
    /// Spark, pink accent.
    public static readonly SpaceAccent Pink = new(name: "pink",
        legacyColors: [Tincture.Rose, Tincture.OhmCoral, Tincture.OhmCream], house: SpaceHouse.Spark.Look,
        swatch: new(0.84, 0.33, 0.57));
    /// Spark, purple accent.
    public static readonly SpaceAccent Purple = new(name: "purple",
        legacyColors: [Tincture.SparkTwilight, Tincture.SparkMulberry, Tincture.OhmButter], house: SpaceHouse.Spark.Look,
        swatch: new(0.54, 0.30, 0.74));
    /// Vigil.
    public static readonly SpaceAccent Graphite = new(name: "graphite",
        legacyColors: [Tincture.VigilOnyx, Tincture.VigilCharcoal, Tincture.VigilAsh], house: SpaceHouse.Vigil.Look,
        swatch: new(0.44, 0.46, 0.50));
    /// Follows the device's system accent color.
    public static readonly SpaceAccent System = new(name: "system",
        legacyColors: [Tincture.Ink, Tincture.Ocean, Tincture.Gold], house: SpaceHouse.Ohm.Look,
        swatch: Tincture.Ocean.Color, followsSystemAccent: true);

    public static IReadOnlyList<SpaceAccent> All { get; } =
        [Indigo, Orange, Teal, Rose, Blue, Green, Pink, Purple, Graphite, System];

    private static readonly IReadOnlyList<SpaceAccent> Fixed = [.. All.Where(accent => !accent.FollowsSystemAccent)];

    #endregion

    #region Variables

    public string Name { get; }

    /// The palette a Space stored before branding existed wears: its
    /// background, primary and secondary color.
    public IReadOnlyList<BrandColor> LegacyColors { get; }

    /// The house look a new Space of this accent wears: a deep Background and a
    /// luminous Accent, either of which may be a gradient, a Pattern a step
    /// above the Background, and the house's arms, which follow those colors.
    /// A Space keeps its copy when this changes.
    public SpaceBranding House { get; }

    /// The one color that stands for the accent, which a color from elsewhere,
    /// such as another browser's Space, is matched against.
    public BrandColor Swatch { get; }

    /// Whether this accent follows the device's system accent color instead of
    /// its fixed swatch.
    public bool FollowsSystemAccent { get; }

    #endregion

    #region Constructors

    private SpaceAccent(string name, IReadOnlyList<Tincture> legacyColors, SpaceBranding house, BrandColor swatch,
        bool followsSystemAccent = false) {
        Name = name;
        LegacyColors = [.. legacyColors.Select(tincture => tincture.Color)];
        House = house;
        Swatch = swatch;
        FollowsSystemAccent = followsSystemAccent;
    }

    #endregion

    #region Actions - Lookup

    public static SpaceAccent? Named(string? name) => All.FirstOrDefault(accent => accent.Name == name);

    /// The default accent for the `number`th Space, counting from one: the
    /// first Space follows the system accent, and later ones cycle through the
    /// fixed house accents.
    public static SpaceAccent DefaultFor(int number) {
        ArgumentOutOfRangeException.ThrowIfLessThan(number, 1);
        return number == 1 ? System : Fixed[(number - 2) % Fixed.Count];
    }

    /// The fixed accent whose swatch lies nearest `color` in red, green and
    /// blue, the first in `All` on a tie.
    public static SpaceAccent Nearest(BrandColor color) {
        ArgumentNullException.ThrowIfNull(color);
        return Fixed.MinBy(accent => Math.Pow(color.Red - accent.Swatch.Red, 2) + Math.Pow(color.Green - accent.Swatch.Green, 2)
            + Math.Pow(color.Blue - accent.Swatch.Blue, 2))!;
    }

    #endregion
}
