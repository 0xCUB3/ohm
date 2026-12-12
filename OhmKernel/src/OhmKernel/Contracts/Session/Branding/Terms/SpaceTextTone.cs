namespace OhmKernel.Contracts;

/// The tone text reads in over a Space's colors, light or dark, as the Mac's
/// `BrowserSpaceForegroundTone`. It pairs with <see cref="SpaceTextColorMode"/>: the mode chooses, the
/// tone is the outcome.
public sealed class SpaceTextTone {
    #region Static Variables

    /// White text, which reads over dark colors.
    public static readonly SpaceTextTone Light = new(name: "light", readsLight: true);

    /// Black text, which reads over light colors.
    public static readonly SpaceTextTone Dark = new(name: "dark", readsLight: false);

    public static IReadOnlyList<SpaceTextTone> All { get; } = [Light, Dark];

    #endregion

    #region Variables

    public string Name { get; }

    /// Whether the text is light.
    public bool ReadsLight { get; }

    /// The gray the text is drawn in, 1 for white and 0 for black.
    internal double TextLevel => ReadsLight ? 1 : 0;

    /// The gray a readability fade draws the colors under this text toward: black under light text and
    /// white under dark, so the text reads more clearly.
    internal double FadeLevel => 1 - TextLevel;

    #endregion

    #region Constructors

    private SpaceTextTone(string name, bool readsLight) {
        Name = name;
        ReadsLight = readsLight;
    }

    #endregion

    #region Actions - Lookup

    public static SpaceTextTone? Named(string? name) => All.FirstOrDefault(tone => tone.Name == name);

    #endregion
}
