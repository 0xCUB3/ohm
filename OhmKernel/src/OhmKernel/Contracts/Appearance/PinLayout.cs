namespace OhmKernel.Contracts;

/// How many pins a row of the pinned grid holds, as the Mac's pin layout
/// choices. The device store spells a layout as its `Name`, so a name never
/// changes, and a layout travels as its index in `All`, so `All` is
/// append-only.
public sealed class PinLayout {
    #region Static Variables

    /// As many pins in each row as balances the rows.
    public static readonly PinLayout Balanced = new(name: "balanced", title: "Balanced rows", preferredColumns: 0, namedCount: null);
    public static readonly PinLayout OnePerRow = new(name: "onePerRow", title: "One per row", preferredColumns: 1, namedCount: null);
    public static readonly PinLayout UpToTwo = new(name: "upToTwo", title: "Up to %lld per row", preferredColumns: 2, namedCount: 2);
    public static readonly PinLayout UpToThree = new(name: "upToThree", title: "Up to %lld per row", preferredColumns: 3, namedCount: 3);
    public static readonly PinLayout UpToFour = new(name: "upToFour", title: "Up to %lld per row", preferredColumns: 4, namedCount: 4);
    public static readonly PinLayout UpToFive = new(name: "upToFive", title: "Up to %lld per row", preferredColumns: 5, namedCount: 5);
    public static readonly PinLayout UpToSix = new(name: "upToSix", title: "Up to %lld per row", preferredColumns: 6, namedCount: 6);

    public static IReadOnlyList<PinLayout> All { get; } = [Balanced, OnePerRow, UpToTwo, UpToThree, UpToFour, UpToFive, UpToSix];

    #endregion

    #region Variables

    public string Name { get; }

    /// What Look and Feel calls the layout.
    [Localized(Argument = nameof(NamedCount))]
    public string Title { get; }

    /// The count the title names, for a layout whose title carries one.
    public int? NamedCount { get; }

    /// The most pins a row holds, the pinned grid's preferred columns: zero
    /// balances the rows.
    public int PreferredColumns { get; }

    #endregion

    #region Constructors

    private PinLayout(string name, string title, int preferredColumns, int? namedCount) {
        Name = name;
        Title = title;
        PreferredColumns = preferredColumns;
        NamedCount = namedCount;
    }

    #endregion

    #region Actions - Lookup

    public static PinLayout? Named(string? name) => All.FirstOrDefault(layout => layout.Name == name);

    #endregion
}
