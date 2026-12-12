namespace OhmKernel.Contracts;

/// Controlled corner radii shared across Ohm surfaces, from a compact control
/// to the rounded band of a large brand surface. `All` is append-only.
public sealed class DesignRadius {
    #region Static Variables

    /// A compact control such as a tag, chip, or small row.
    public static readonly DesignRadius Compact = new(name: "compact", points: 8);

    /// A standard interactive control such as a button or input field.
    public static readonly DesignRadius Control = new(name: "control", points: 12);

    /// A card resting on a surface.
    public static readonly DesignRadius Card = new(name: "card", points: 16);

    /// A panel or sheet floating over content.
    public static readonly DesignRadius Panel = new(name: "panel", points: 24);

    /// The rounded band of a large brand surface.
    public static readonly DesignRadius Band = new(name: "band", points: 48);

    /// Every corner radius token, in wire tag order.
    public static IReadOnlyList<DesignRadius> All { get; } = [Compact, Control, Card, Panel, Band];

    #endregion

    #region Variables

    /// The token's stable name.
    public string Name { get; }

    /// The corner radius, in points (CSS pixels on the desktop interface).
    public double Points { get; }

    #endregion

    #region Constructors

    private DesignRadius(string name, double points) {
        Name = name;
        Points = points;
    }

    #endregion

    #region Actions - Lookup

    /// The corner radius named `name`, or null if none matches.
    public static DesignRadius? Named(string? name) => All.FirstOrDefault(radius => radius.Name == name);

    #endregion
}
