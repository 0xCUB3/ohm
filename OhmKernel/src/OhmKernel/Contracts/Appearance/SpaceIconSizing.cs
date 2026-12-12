namespace OhmKernel.Contracts;

/// How the Space switcher sizes its Spaces: fitted to the strip it stands in,
/// or at the scale the person set, as the Mac's `BrowserSpaceIconSizing`.
/// Look and Feel offers it as a switch, so it has no title. The device store
/// spells a sizing as its `Name`, so a name never changes, and a sizing
/// travels as its index in `All`, so `All` is append-only.
public sealed class SpaceIconSizing {
    #region Static Variables

    public static readonly SpaceIconSizing Automatic = new(name: "automatic", fitsStrip: true);
    public static readonly SpaceIconSizing Manual = new(name: "manual", fitsStrip: false);

    public static IReadOnlyList<SpaceIconSizing> All { get; } = [Automatic, Manual];

    #endregion

    #region Variables

    public string Name { get; }

    /// Whether the switcher works its scale out from the strip's width,
    /// rather than keeping the Space icon scale the person set.
    public bool FitsStrip { get; }

    #endregion

    #region Constructors

    private SpaceIconSizing(string name, bool fitsStrip) {
        Name = name;
        FitsStrip = fitsStrip;
    }

    #endregion

    #region Actions - Lookup

    public static SpaceIconSizing? Named(string? name) => All.FirstOrDefault(sizing => sizing.Name == name);

    #endregion
}
