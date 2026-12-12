namespace OhmKernel.Contracts;

/// Where a window shows a page's address, navigation and site controls: in the
/// sidebar, or in a bar along the top of every page's card, as the Mac's
/// `BrowserAddressBarPlacement`. The device store spells a placement as its
/// `Name`, so a name never changes, and a placement travels as its index in
/// `All`, so `All` is append-only.
public sealed class AddressBarPlacement {
    #region Static Variables

    /// The sidebar holds the navigation strip, the address field and the
    /// pinned extensions above the tabs.
    public static readonly AddressBarPlacement Sidebar = new(name: "sidebar", title: "Sidebar", showsBarInPageCards: false);
    /// Every page's card carries the bar along its top edge, one bar per card
    /// in a split, and the sidebar keeps only what is not the page's.
    public static readonly AddressBarPlacement Top = new(name: "top", title: "Top", showsBarInPageCards: true);

    public static IReadOnlyList<AddressBarPlacement> All { get; } = [Sidebar, Top];

    #endregion

    #region Variables

    public string Name { get; }

    /// What Look and Feel calls the placement.
    [Localized]
    public string Title { get; }

    /// Whether each page's card carries the address bar, and the sidebar
    /// leaves out its navigation strip, address field and pinned extensions.
    public bool ShowsBarInPageCards { get; }

    #endregion

    #region Constructors

    private AddressBarPlacement(string name, string title, bool showsBarInPageCards) {
        Name = name;
        Title = title;
        ShowsBarInPageCards = showsBarInPageCards;
    }

    #endregion

    #region Actions - Lookup

    public static AddressBarPlacement? Named(string? name) => All.FirstOrDefault(placement => placement.Name == name);

    #endregion
}
