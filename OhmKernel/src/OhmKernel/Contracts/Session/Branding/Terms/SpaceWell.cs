namespace OhmKernel.Contracts;

/// A color of a Space's sidebar, by what it paints there and its place in the Space's palette,
/// as the Mac's `BrowserSpaceBrandColorRole`. A well travels as its index in <see cref="All"/>, so
/// <see cref="All"/> is append-only.
public sealed class SpaceWell {
    #region Static Variables

    /// The sidebar behind the tabs.
    public static readonly SpaceWell Background = new(slot: 0, name: "background", title: "Background",
        caption: "The sidebar behind your tabs", addTitle: "Add Background Color", removeTitle: "Remove Background Color",
        reading: look => look.BackgroundFill, setting: (look, fill) => look.WithBackgroundFill(fill));

    /// Selected tabs, pins, the address field and the Space picker.
    public static readonly SpaceWell Accent = new(slot: 1, name: "accent", title: "Accent",
        caption: "Selected tabs, pins, the address field and the Space picker", addTitle: "Add Accent Color",
        removeTitle: "Remove Accent Color", reading: look => look.AccentFill, setting: (look, fill) => look.WithAccentFill(fill));

    /// The pattern's last band and the gradient's end.
    public static readonly SpaceWell Pattern = new(slot: 2, name: "pattern", title: "Pattern",
        caption: "The pattern’s last band and the gradient’s end", addTitle: "Add Pattern Color", removeTitle: "Remove Pattern Color",
        reading: look => look.PatternFill, setting: (look, fill) => look.WithSlotFill(fill, slot: 2));

    /// Every well, in palette order.
    public static IReadOnlyList<SpaceWell> All { get; } = [Background, Accent, Pattern];

    #endregion

    #region Variables

    /// The well's place in the Space's colors.
    public int Slot { get; }

    public string Name { get; }

    [Localized]
    public string Title { get; }

    /// What the color paints, in one line.
    [Localized]
    public string Caption { get; }

    [Localized]
    public string AddTitle { get; }

    [Localized]
    public string RemoveTitle { get; }

    private readonly Func<SpaceBranding, ColorFill> reading;
    private readonly Func<SpaceBranding, ColorFill, SpaceBranding> setting;

    #endregion

    #region Constructors

    private SpaceWell(int slot, string name, string title, string caption, string addTitle, string removeTitle,
        Func<SpaceBranding, ColorFill> reading, Func<SpaceBranding, ColorFill, SpaceBranding> setting) {
        Slot = slot;
        Name = name;
        Title = title;
        Caption = caption;
        AddTitle = addTitle;
        RemoveTitle = removeTitle;
        this.reading = reading;
        this.setting = setting;
    }

    #endregion

    #region Actions - Lookup

    public static SpaceWell? Named(string? name) => All.FirstOrDefault(well => well.Name == name);

    #endregion

    #region Actions - Looks

    /// The fill this well holds in `look`, as the Mac's `SpaceBranding.wellFill(_:)`.
    internal ColorFill Fill(SpaceBranding look) {
        ArgumentNullException.ThrowIfNull(look);
        return reading(look);
    }

    /// `look` with this well holding `fill`, as the Mac's `SpaceBranding.setWellFill(_:of:)` sets it.
    internal SpaceBranding Setting(SpaceBranding look, ColorFill fill) {
        ArgumentNullException.ThrowIfNull(look);
        ArgumentNullException.ThrowIfNull(fill);
        return setting(look, fill);
    }

    #endregion
}
