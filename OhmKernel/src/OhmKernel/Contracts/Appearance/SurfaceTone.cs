namespace OhmKernel.Contracts;

/// Whether the surfaces drawn in the device's material, and the text on them,
/// read light or dark: as their Space reads, always light, always dark, or as
/// the window does, as the Mac's `OhmSurfaceTone`. Each platform works the
/// scheme out from its own, through the generated visitor. The device store
/// spells a tone as its `Name`, so a name never changes, and a tone travels as
/// its index in `All`, so `All` is append-only.
[HasVisitor]
public sealed class SurfaceTone {
    #region Static Variables

    /// As the Space the surface stands on reads.
    public static readonly SurfaceTone Automatic = new(name: "automatic", title: "Automatic");
    public static readonly SurfaceTone Light = new(name: "light", title: "Light");
    public static readonly SurfaceTone Dark = new(name: "dark", title: "Dark");
    /// As the window reads, the same on every Space.
    public static readonly SurfaceTone System = new(name: "system", title: "System");

    public static IReadOnlyList<SurfaceTone> All { get; } = [Automatic, Light, Dark, System];

    #endregion

    #region Variables

    public string Name { get; }

    /// What Look and Feel calls the tone.
    [Localized]
    public string Title { get; }

    #endregion

    #region Constructors

    private SurfaceTone(string name, string title) {
        Name = name;
        Title = title;
    }

    #endregion

    #region Actions - Lookup

    public static SurfaceTone? Named(string? name) => All.FirstOrDefault(tone => tone.Name == name);

    #endregion
}
