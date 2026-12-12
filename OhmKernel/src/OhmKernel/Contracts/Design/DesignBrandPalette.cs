namespace OhmKernel.Contracts;

/// The house colors of Ohm's identity, shared by its public brand and its
/// first-party surfaces: cream, paper and ink for grounds and text, Ohm blue
/// for anything a person can press or select, and butter, coral and sky, the
/// three paper banners of the mark, kept for the mark, ohms, gradients and
/// marketing, never for actions. `All` is append-only.
public sealed class DesignBrandPalette {
    #region Static Variables

    /// Deep brand navy used for light-mode display text and the mark's ground.
    public static readonly DesignBrandPalette Ink = new(name: "ink", color: new(Red: 23, Green: 34, Blue: 56));

    /// Blue-gray ground used to soften setup rooms in dark appearance.
    public static readonly DesignBrandPalette Slate = new(name: "slate", color: new(Red: 43, Green: 58, Blue: 92));

    /// Warm near-black canvas in dark appearance, beneath charcoal panels.
    public static readonly DesignBrandPalette Cinder = new(name: "cinder", color: new(Red: 24, Green: 22, Blue: 18));

    /// Warm dark neutral surface that stands for paper in dark appearance.
    public static readonly DesignBrandPalette Charcoal = new(name: "charcoal", color: new(Red: 40, Green: 37, Blue: 31));

    /// Warm light canvas ground for first-party pages.
    public static readonly DesignBrandPalette Cream = new(name: "cream", color: new(Red: 251, Green: 245, Blue: 230));

    /// Raised card and flyout surface in light appearance, and dark-mode display text.
    public static readonly DesignBrandPalette Paper = new(name: "paper", color: new(Red: 255, Green: 253, Blue: 247));

    /// Warm ground under a control on cream, such as a segmented picker's track.
    public static readonly DesignBrandPalette Parchment = new(name: "parchment", color: new(Red: 246, Green: 238, Blue: 219));

    /// Warm hairline stroke around a card on cream.
    public static readonly DesignBrandPalette Hairline = new(name: "hairline", color: new(Red: 234, Green: 223, Blue: 198));

    /// Primary interactive brand color for controls a person can press or select:
    /// Ohm copper, in the slot and under the name Ohm blue held.
    public static readonly DesignBrandPalette OhmBlue = new(name: "ohmBlue", color: new(Red: 190, Green: 78, Blue: 32));

    /// Front paper banner yellow of the Ohm mark and dark-mode small caps labels.
    public static readonly DesignBrandPalette Butter = new(name: "butter", color: new(Red: 242, Green: 193, Blue: 78));

    /// Middle paper banner coral of the Ohm mark.
    public static readonly DesignBrandPalette Coral = new(name: "coral", color: new(Red: 233, Green: 96, Blue: 75));

    /// Back paper banner sky blue of the Ohm mark.
    public static readonly DesignBrandPalette Sky = new(name: "sky", color: new(Red: 98, Green: 169, Blue: 216));

    /// Soft brand sage used in ohms and editorial accents.
    public static readonly DesignBrandPalette Sage = new(name: "sage", color: new(Red: 141, Green: 191, Blue: 154));

    /// Small caps label gold on cream.
    public static readonly DesignBrandPalette Gold = new(name: "gold", color: new(Red: 138, Green: 106, Blue: 34));

    /// Near-black shadow cast by the Ohm mark's paper banners.
    public static readonly DesignBrandPalette MarkShadow = new(name: "markShadow", color: new(Red: 6, Green: 10, Blue: 20));

    /// Every brand palette color, in wire tag order.
    public static IReadOnlyList<DesignBrandPalette> All { get; } = [
        Ink, Slate, Cinder, Charcoal, Cream, Paper, Parchment, Hairline, OhmBlue, Butter, Coral, Sky, Sage, Gold,
        MarkShadow
    ];

    #endregion

    #region Variables

    /// The token's stable name.
    public string Name { get; }

    /// The color's 8-bit sRGB channels.
    public DesignRgb Color { get; }

    #endregion

    #region Constructors

    private DesignBrandPalette(string name, DesignRgb color) {
        Name = name;
        Color = color;
    }

    #endregion

    #region Actions - Lookup

    /// The palette color named `name`, or null if none matches.
    public static DesignBrandPalette? Named(string? name) => All.FirstOrDefault(swatch => swatch.Name == name);

    #endregion
}
