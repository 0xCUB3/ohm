namespace OhmKernel.Contracts;

/// Whether a Space's sidebar wears its banner or a gradient. Platforms dispatch rendering through the generated visitor.
[HasVisitor]
public sealed class SpaceThemeMode {
    #region Types

    /// Each mode is drawn by a different view, so the code that draws a sidebar switches over the kind.
    public enum Kinds { Banner, Gradient }

    #endregion

    #region Static Variables

    /// A patterned banner drawn from the Space's palette slots.
    public static readonly SpaceThemeMode Banner = new(kind: Kinds.Banner, name: "banner", title: "Banner");

    /// A single gradient sweeping across the Space's colors.
    public static readonly SpaceThemeMode Gradient = new(kind: Kinds.Gradient, name: "gradient", title: "Gradient");

    /// Every theme mode, in wire tag order.
    public static IReadOnlyList<SpaceThemeMode> All { get; } = [Banner, Gradient];

    #endregion

    #region Variables

    /// The member case tag for this theme mode.
    public Kinds Kind { get; }

    /// The stored and wire name of this theme mode.
    public string Name { get; }

    /// The choice's name where a person picks it.
    [Localized]
    public string Title { get; }

    #endregion

    #region Constructors

    private SpaceThemeMode(Kinds kind, string name, string title) {
        Kind = kind;
        Name = name;
        Title = title;
    }

    #endregion

    #region Actions - Lookup

    /// The theme mode with stored name `name`, or null if none matches.
    public static SpaceThemeMode? Named(string? name) => All.FirstOrDefault(mode => mode.Name == name);

    #endregion
}
