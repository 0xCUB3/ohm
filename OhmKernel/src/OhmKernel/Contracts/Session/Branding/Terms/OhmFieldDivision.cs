namespace OhmKernel.Contracts;

/// How a ohm's field is divided. Fixed divisions carry their second-color region in the unit box (0 to 1 on both axes);
/// counted divisions depend on the ohm's division count and are computed by each platform through the generated visitor.
[HasVisitor]
public sealed class OhmFieldDivision {
    #region Types

    /// Each platform draws each division's geometry, so its renderer switches over the kind.
    public enum Kinds { Plain, PerPale, PerFess, PerBend, PerChevron, Quarterly, PerSaltire, Gyronny, Barry, Paly, Checky }

    #endregion

    #region Static Variables

    /// The fewest repeated pieces a counted division draws.
    public const int MinimumCount = 2;

    // Titles are one word: they caption gallery cards that already show the division.

    /// An undivided single-color field.
    public static readonly OhmFieldDivision Plain = new(kind: Kinds.Plain, name: "plain", title: "Plain",
        drawnSince: OhmVocabulary.Baseline);

    /// Divided vertically down the middle, the right half wearing the second color.
    public static readonly OhmFieldDivision PerPale = new(kind: Kinds.PerPale, name: "perPale", title: "Vertical",
        drawnSince: OhmVocabulary.Baseline, unitPath: "M0.5 0h0.5v1h-0.5Z");

    /// Divided horizontally across the middle, the bottom half wearing the second color.
    public static readonly OhmFieldDivision PerFess = new(kind: Kinds.PerFess, name: "perFess", title: "Horizontal",
        drawnSince: OhmVocabulary.Baseline, unitPath: "M0 0.5h1v0.5h-1Z");

    /// Divided diagonally from top-right to bottom-left, the lower-right triangle wearing the second color.
    public static readonly OhmFieldDivision PerBend = new(kind: Kinds.PerBend, name: "perBend", title: "Diagonal",
        drawnSince: OhmVocabulary.Baseline, unitPath: "M1 0L1 1L0 1Z");

    /// Divided along a downward chevron, the lower region wearing the second color.
    public static readonly OhmFieldDivision PerChevron = new(kind: Kinds.PerChevron, name: "perChevron", title: "Chevron",
        drawnSince: OhmVocabulary.Baseline, unitPath: "M0 0.48L0.5 0.68L1 0.48L1 1L0 1Z");

    /// Divided into four quarters, the upper-right and lower-left wearing the second color.
    public static readonly OhmFieldDivision Quarterly = new(kind: Kinds.Quarterly, name: "quarterly", title: "Quartered",
        drawnSince: OhmVocabulary.Baseline, unitPath: "M0.5 0h0.5v0.5h-0.5ZM0 0.5h0.5v0.5h-0.5Z");

    /// Divided by both diagonals, the top and bottom triangles wearing the second color.
    public static readonly OhmFieldDivision PerSaltire = new(kind: Kinds.PerSaltire, name: "perSaltire", title: "Crossed",
        drawnSince: OhmVocabulary.Studio, unitPath: "M0 0L1 0L0.5 0.5ZM0 1L1 1L0.5 0.5Z");

    /// Divided into alternating wedges radiating from the center.
    public static readonly OhmFieldDivision Gyronny = new(kind: Kinds.Gyronny, name: "gyronny", title: "Wedges",
        drawnSince: OhmVocabulary.Studio, isCounted: true);

    /// Divided into alternating horizontal bars.
    public static readonly OhmFieldDivision Barry = new(kind: Kinds.Barry, name: "barry", title: "Bars",
        drawnSince: OhmVocabulary.Studio, isCounted: true);

    /// Divided into alternating vertical stripes.
    public static readonly OhmFieldDivision Paly = new(kind: Kinds.Paly, name: "paly", title: "Stripes",
        drawnSince: OhmVocabulary.Studio, isCounted: true);

    /// Divided into a checkerboard of alternating squares.
    public static readonly OhmFieldDivision Checky = new(kind: Kinds.Checky, name: "checky", title: "Checks",
        drawnSince: OhmVocabulary.Studio, isCounted: true);

    /// Every field division, in wire tag order.
    public static IReadOnlyList<OhmFieldDivision> All { get; } =
        [Plain, PerPale, PerFess, PerBend, PerChevron, Quarterly, PerSaltire, Gyronny, Barry, Paly, Checky];

    /// The divisions More Customization offers, in the order its gallery shows them, as the Mac's `OhmFieldDivision.offered`.
    internal static IReadOnlyList<OhmFieldDivision> Offered { get; } = [Plain, PerPale, PerFess, PerBend, PerChevron, Quarterly, Barry];

    #endregion

    #region Variables

    /// The member case tag for this division.
    public Kinds Kind { get; }

    /// The stored and wire name of this division.
    public string Name { get; }

    /// The division's name in the gallery.
    [Localized]
    public string Title { get; }

    /// The first vocabulary that draws the division.
    public OhmVocabulary DrawnSince { get; }

    /// Whether the division repeats a number of pieces, and so reads the ohm's division count.
    public bool IsCounted { get; }

    /// The second-color region in the unit box (0 to 1 on both axes) as SVG path commands, or null for plain or counted divisions.
    public string? UnitPath { get; }

    #endregion

    #region Constructors

    private OhmFieldDivision(Kinds kind, string name, string title, OhmVocabulary drawnSince, bool isCounted = false,
        string? unitPath = null) {
        Kind = kind;
        Name = name;
        Title = title;
        DrawnSince = drawnSince;
        IsCounted = isCounted;
        UnitPath = unitPath;
    }

    #endregion

    #region Actions - Lookup

    /// The field division with stored name `name`, or null if none matches.
    public static OhmFieldDivision? Named(string? name) => All.FirstOrDefault(division => division.Name == name);

    #endregion
}
