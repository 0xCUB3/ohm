namespace OhmKernel.Contracts;

/// What the address field shows of a page's address while it is not being
/// edited, as the Mac's address display choice. The device store spells a
/// display as its `Name`, so a name never changes, and a display travels as
/// its index in `All`, so `All` is append-only.
public sealed class AddressDisplay {
    #region Static Variables

    /// The site over its path, on two lines.
    public static readonly AddressDisplay TwoLines = new(name: "twoLines", title: "Two lines", showsPath: true, stacksPath: true);
    /// The site and its path on one line, cut short after the site.
    public static readonly AddressDisplay OneLine = new(name: "oneLine", title: "One line", showsPath: true, stacksPath: false);
    /// The site alone.
    public static readonly AddressDisplay SiteOnly = new(name: "siteOnly", title: "Site only", showsPath: false, stacksPath: false);

    public static IReadOnlyList<AddressDisplay> All { get; } = [TwoLines, OneLine, SiteOnly];

    #endregion

    #region Variables

    public string Name { get; }

    /// What Look and Feel calls the display.
    [Localized]
    public string Title { get; }

    /// Whether the field shows the page's path beside its site.
    public bool ShowsPath { get; }

    /// Whether the path stands on a line of its own, under the site.
    public bool StacksPath { get; }

    #endregion

    #region Constructors

    private AddressDisplay(string name, string title, bool showsPath, bool stacksPath) {
        Name = name;
        Title = title;
        ShowsPath = showsPath;
        StacksPath = stacksPath;
    }

    #endregion

    #region Actions - Lookup

    public static AddressDisplay? Named(string? name) => All.FirstOrDefault(display => display.Name == name);

    #endregion
}
