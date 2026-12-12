namespace OhmKernel.Contracts;

/// How a tab shows a status its page is in, such as playing sound: as a badge
/// on its icon, or in place of its icon, as the Mac's tab status choice. The
/// device store spells a style as its `Name`, so a name never changes, and a
/// style travels as its index in `All`, so `All` is append-only.
public sealed class TabStatusStyle {
    #region Static Variables

    public static readonly TabStatusStyle Badge = new(name: "badge", title: "Badge", replacesIcon: false);
    public static readonly TabStatusStyle ReplaceIcon = new(name: "icon", title: "Replace Icon", replacesIcon: true);

    public static IReadOnlyList<TabStatusStyle> All { get; } = [Badge, ReplaceIcon];

    #endregion

    #region Variables

    public string Name { get; }

    /// What Look and Feel calls the style.
    [Localized]
    public string Title { get; }

    /// Whether a tab with a status shows it in place of its icon.
    public bool ReplacesIcon { get; }

    #endregion

    #region Constructors

    private TabStatusStyle(string name, string title, bool replacesIcon) {
        Name = name;
        Title = title;
        ReplacesIcon = replacesIcon;
    }

    #endregion

    #region Actions - Lookup

    public static TabStatusStyle? Named(string? name) => All.FirstOrDefault(style => style.Name == name);

    #endregion
}
