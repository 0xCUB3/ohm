namespace OhmKernel.Contracts;

/// Whether sidebar text follows the banner, stays light or dark, or follows
/// the device's light or dark appearance.
public sealed class SpaceTextColorMode {
    #region Types

    /// Each platform maps each mode to its own text tone, so the code that picks the tone switches over the kind.
    public enum Kinds { Automatic, Light, Dark, System }

    #endregion

    #region Static Variables

    /// The text reads in whichever tone reads best over the Space's colors.
    public static readonly SpaceTextColorMode Automatic = new(Kinds.Automatic, "automatic", "Automatic", forcing: _ => null);

    /// The text stays light.
    public static readonly SpaceTextColorMode Light = new(Kinds.Light, "light", "Light", forcing: _ => SpaceTextTone.Light);

    /// The text stays dark.
    public static readonly SpaceTextColorMode Dark = new(Kinds.Dark, "dark", "Dark", forcing: _ => SpaceTextTone.Dark);

    /// The text reads as the window's own does.
    public static readonly SpaceTextColorMode System = new(Kinds.System, "system", "System", forcing: window => window);

    public static IReadOnlyList<SpaceTextColorMode> All { get; } = [Automatic, Light, Dark, System];

    #endregion

    #region Variables

    public Kinds Kind { get; }
    public string Name { get; }

    /// The choice's name where a person picks it.
    [Localized]
    public string Title { get; }

    private readonly Func<SpaceTextTone, SpaceTextTone?> forcing;

    #endregion

    #region Constructors

    private SpaceTextColorMode(Kinds kind, string name, string title, Func<SpaceTextTone, SpaceTextTone?> forcing) {
        Kind = kind;
        Name = name;
        Title = title;
        this.forcing = forcing;
    }

    #endregion

    #region Actions - Lookup

    public static SpaceTextColorMode? Named(string? name) => All.FirstOrDefault(mode => mode.Name == name);

    #endregion

    #region Actions - Text

    /// The tone this mode keeps a Space's text in over a window whose own text reads `window`, or null
    /// where the Space's colors decide, as the Mac's `SpaceTextColorMode.foregroundTone(system:)`.
    internal SpaceTextTone? Forced(SpaceTextTone window) {
        ArgumentNullException.ThrowIfNull(window);
        return forcing(window);
    }

    #endregion
}
