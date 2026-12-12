namespace OhmKernel.Contracts;

/// The material every sidebar layer above the base is drawn with: pinned
/// tiles, the selected tab, folders, Split View groups, the address field, the
/// extension strip and widget cards, as the Mac's `OhmSurfaceMaterial`. Each
/// platform draws a member with a material of its own, through the generated
/// visitor. `All` runs from the most see-through to the most solid, the order
/// Look and Feel's slider takes; the device store spells a material as its
/// `Name`, so a name never changes, and a material travels as its index in
/// `All`, so `All` is append-only.
[HasVisitor]
public sealed class SurfaceMaterial {
    #region Static Variables

    public static readonly SurfaceMaterial UltraThin = new(name: "ultraThin", title: "Ultra Thin");
    public static readonly SurfaceMaterial Thin = new(name: "thin", title: "Thin");
    public static readonly SurfaceMaterial Regular = new(name: "regular", title: "Regular");
    public static readonly SurfaceMaterial Thick = new(name: "thick", title: "Thick");
    public static readonly SurfaceMaterial UltraThick = new(name: "ultraThick", title: "Ultra Thick");

    public static IReadOnlyList<SurfaceMaterial> All { get; } = [UltraThin, Thin, Regular, Thick, UltraThick];

    #endregion

    #region Variables

    public string Name { get; }

    /// What Look and Feel calls the material.
    [Localized]
    public string Title { get; }

    /// Where the material stands from the thinnest, as the Mac's
    /// `OhmSurfaceMaterial.position` counts it for its slider.
    internal int Position => All.ToList().IndexOf(this);

    #endregion

    #region Constructors

    private SurfaceMaterial(string name, string title) {
        Name = name;
        Title = title;
    }

    #endregion

    #region Actions - Lookup

    public static SurfaceMaterial? Named(string? name) => All.FirstOrDefault(material => material.Name == name);

    /// The material at the position nearest `position`, held between the
    /// thinnest and the thickest, as the Mac's `OhmSurfaceMaterial.at(position:)`.
    internal static SurfaceMaterial AtPosition(double position) => double.IsFinite(position)
        ? All[(int)Math.Clamp(Math.Round(position, MidpointRounding.AwayFromZero), 0, All.Count - 1)]
        : Regular;

    #endregion
}
