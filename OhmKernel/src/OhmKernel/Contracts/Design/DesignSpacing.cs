namespace OhmKernel.Contracts;

/// Shared spacing increments for Ohm-authored chrome and content. `All` is
/// append-only.
public sealed class DesignSpacing {
    #region Static Variables

    /// Tight hairline separation between paired elements.
    public static readonly DesignSpacing ExtraExtraSmall = new(name: "extraExtraSmall", points: 2);

    /// Compact inline gap between tightly related elements.
    public static readonly DesignSpacing ExtraSmall = new(name: "extraSmall", points: 4);

    /// Standard small gap between controls or labels.
    public static readonly DesignSpacing Small = new(name: "small", points: 8);

    /// Default medium padding and control spacing.
    public static readonly DesignSpacing Medium = new(name: "medium", points: 12);

    /// Standard container padding.
    public static readonly DesignSpacing Large = new(name: "large", points: 16);

    /// Generous padding inside cards and dialogs.
    public static readonly DesignSpacing ExtraLarge = new(name: "extraLarge", points: 20);

    /// Broad separation between major elements.
    public static readonly DesignSpacing ExtraExtraLarge = new(name: "extraExtraLarge", points: 24);

    /// Separation between distinct sections.
    public static readonly DesignSpacing Section = new(name: "section", points: 32);

    /// Outer margin around full-screen brand surfaces.
    public static readonly DesignSpacing Screen = new(name: "screen", points: 40);

    /// Every spacing token, in wire tag order.
    public static IReadOnlyList<DesignSpacing> All { get; } = [
        ExtraExtraSmall, ExtraSmall, Small, Medium, Large, ExtraLarge, ExtraExtraLarge, Section, Screen
    ];

    #endregion

    #region Variables

    /// The token's stable name.
    public string Name { get; }

    /// The spacing measure, in points (CSS pixels on the desktop interface).
    public double Points { get; }

    #endregion

    #region Constructors

    private DesignSpacing(string name, double points) {
        Name = name;
        Points = points;
    }

    #endregion

    #region Actions - Lookup

    /// The spacing token named `name`, or null if none matches.
    public static DesignSpacing? Named(string? name) => All.FirstOrDefault(spacing => spacing.Name == name);

    #endregion
}
