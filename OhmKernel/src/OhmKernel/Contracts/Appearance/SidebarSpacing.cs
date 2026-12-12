namespace OhmKernel.Contracts;

/// How much room the sidebar keeps between what it stacks: its rows, the
/// address field, the pins, and the headers of its sections, as the Mac's
/// `BrowserSidebarSpacing`. Each is a share of the room the sidebar is
/// designed with; the rows keep the size the tab size gives them. The device
/// store spells a spacing as its `Name`, so a name never changes, and a
/// spacing travels as its index in `All`, so `All` is append-only.
public sealed class SidebarSpacing {
    #region Static Variables

    /// No room between rows, and the least between everything else.
    public static readonly SidebarSpacing None = new(name: "none", title: "None", factor: 0);
    public static readonly SidebarSpacing Tight = new(name: "tight", title: "Tight", factor: 0.5);
    /// The room the sidebar is designed with.
    public static readonly SidebarSpacing Standard = new(name: "default", title: "Default", factor: 1);
    public static readonly SidebarSpacing Relaxed = new(name: "relaxed", title: "Relaxed", factor: 1.5);

    public static IReadOnlyList<SidebarSpacing> All { get; } = [None, Tight, Standard, Relaxed];

    #endregion

    #region Variables

    public string Name { get; }

    /// What Look and Feel calls the spacing.
    [Localized]
    public string Title { get; }

    /// The share of the designed room this spacing keeps.
    public double Factor { get; }

    #endregion

    #region Constructors

    private SidebarSpacing(string name, string title, double factor) {
        Name = name;
        Title = title;
        Factor = factor;
    }

    #endregion

    #region Actions - Lookup

    public static SidebarSpacing? Named(string? name) => All.FirstOrDefault(spacing => spacing.Name == name);

    #endregion
}
