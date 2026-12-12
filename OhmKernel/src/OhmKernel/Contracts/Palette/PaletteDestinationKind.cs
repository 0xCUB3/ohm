namespace OhmKernel.Contracts;

/// What kind of thing a remembered pick leads to. The device store spells a
/// kind as its `Name`, so a name never changes. Wire order is append-only.
public sealed class PaletteDestinationKind {
    #region Static Variables

    /// A web address grouped by the way the palette remembers it.
    public static readonly PaletteDestinationKind Address = new(name: "address");
    /// A folder whose first tab the row shows.
    public static readonly PaletteDestinationKind Folder = new(name: "folder");
    /// A catalog command.
    public static readonly PaletteDestinationKind Command = new(name: "command");
    /// A Space the palette may switch to.
    public static readonly PaletteDestinationKind Space = new(name: "space");
    /// A destination within Settings.
    public static readonly PaletteDestinationKind SettingsPage = new(name: "settingsPage");
    /// A palette narrowing.
    public static readonly PaletteDestinationKind Scope = new(name: "scope");

    /// The kinds in wire order.
    public static IReadOnlyList<PaletteDestinationKind> All { get; } = [Address, Folder, Command, Space, SettingsPage, Scope];

    #endregion

    #region Variables

    /// The stable name in device storage.
    public string Name { get; }

    #endregion

    #region Constructors

    /// Creates a remembered destination kind.
    private PaletteDestinationKind(string name) => Name = name;

    #endregion

    #region Actions - Lookup

    /// Looks up a kind using its stored name.
    public static PaletteDestinationKind? Named(string? name) => All.FirstOrDefault(kind => kind.Name == name);

    #endregion
}
