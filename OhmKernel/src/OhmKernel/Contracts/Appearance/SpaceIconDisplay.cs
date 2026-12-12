namespace OhmKernel.Contracts;

/// How the Space switcher shows every Space: its icon, or a plain dot whose
/// shade says which Space is shown and which share its group, as the Mac's
/// `BrowserSpaceIconDisplay`. The device store spells a display as its
/// `Name`, so a name never changes, and a display travels as its index in
/// `All`, so `All` is append-only.
public sealed class SpaceIconDisplay {
    #region Static Variables

    public static readonly SpaceIconDisplay Icons = new(name: "icons", title: "Icons", showsDots: false);
    public static readonly SpaceIconDisplay Dots = new(name: "dots", title: "Dots", showsDots: true);

    public static IReadOnlyList<SpaceIconDisplay> All { get; } = [Icons, Dots];

    #endregion

    #region Variables

    public string Name { get; }

    /// What Look and Feel calls the display.
    [Localized]
    public string Title { get; }

    /// Whether the switcher draws dots in place of icons, with no track,
    /// group outline or highlight.
    public bool ShowsDots { get; }

    #endregion

    #region Constructors

    private SpaceIconDisplay(string name, string title, bool showsDots) {
        Name = name;
        Title = title;
        ShowsDots = showsDots;
    }

    #endregion

    #region Actions - Lookup

    public static SpaceIconDisplay? Named(string? name) => All.FirstOrDefault(display => display.Name == name);

    #endregion
}
