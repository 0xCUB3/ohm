namespace OhmKernel.Contracts;

/// Which tabs wear a border in their color, as the Mac's "Color borders"
/// choice: the selected tab alone, pins as well, or every tab. The device
/// store spells a scope as its `Name`, so a name never changes, and a scope
/// travels as its index in `All`, so `All` is append-only.
public sealed class TabBorderScope {
    #region Static Variables

    public static readonly TabBorderScope Selected = new(name: "selected", title: "Selected", bordersPins: false, bordersEveryTab: false);
    public static readonly TabBorderScope Pinned = new(name: "pinned", title: "Pins", bordersPins: true, bordersEveryTab: false);
    public static readonly TabBorderScope AllTabs = new(name: "all", title: "All tabs", bordersPins: true, bordersEveryTab: true);

    public static IReadOnlyList<TabBorderScope> All { get; } = [Selected, Pinned, AllTabs];

    #endregion

    #region Variables

    public string Name { get; }

    /// What Look and Feel calls the scope.
    [Localized]
    public string Title { get; }

    /// Whether every pin wears a border, selected or not.
    public bool BordersPins { get; }

    /// Whether every tab wears a border, which keeps the sidebar's rows far
    /// enough apart that the borders never touch.
    public bool BordersEveryTab { get; }

    #endregion

    #region Constructors

    private TabBorderScope(string name, string title, bool bordersPins, bool bordersEveryTab) {
        Name = name;
        Title = title;
        BordersPins = bordersPins;
        BordersEveryTab = bordersEveryTab;
    }

    #endregion

    #region Actions - Lookup

    public static TabBorderScope? Named(string? name) => All.FirstOrDefault(scope => scope.Name == name);

    #endregion
}
