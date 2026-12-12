namespace OhmKernel.Contracts;

/// Whether Ohm draws its windows light, dark, or as the system does at the
/// moment, which follows the system as it changes through the day, as the
/// Mac's `BrowserAppearanceMode`. The device store spells a mode as its
/// `Name`, so a name never changes, and a mode travels as its index in `All`,
/// so `All` is append-only.
public sealed class AppearanceMode {
    #region Static Variables

    public static readonly AppearanceMode System = new(name: "system", title: "System", followsSystem: true, drawsDark: false);
    public static readonly AppearanceMode Light = new(name: "light", title: "Light", followsSystem: false, drawsDark: false);
    public static readonly AppearanceMode Dark = new(name: "dark", title: "Dark", followsSystem: false, drawsDark: true);

    public static IReadOnlyList<AppearanceMode> All { get; } = [System, Light, Dark];

    #endregion

    #region Variables

    public string Name { get; }

    /// What Look and Feel calls the mode.
    [Localized]
    public string Title { get; }

    /// Whether windows draw as the system does at the moment.
    public bool FollowsSystem { get; }

    /// Whether windows draw dark where the mode does not follow the system.
    public bool DrawsDark { get; }

    #endregion

    #region Constructors

    private AppearanceMode(string name, string title, bool followsSystem, bool drawsDark) {
        Name = name;
        Title = title;
        FollowsSystem = followsSystem;
        DrawsDark = drawsDark;
    }

    #endregion

    #region Actions - Lookup

    public static AppearanceMode? Named(string? name) => All.FirstOrDefault(mode => mode.Name == name);

    #endregion
}
