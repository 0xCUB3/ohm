namespace OhmKernel.Contracts;

/// Which way a page's history menu lists: the pages before the one it shows,
/// as the back control's menu does, or the pages after it, as the forward
/// control's does, nearest first. `All` is append-only, since a direction
/// travels as its index.
public sealed class HistoryMenuDirection {
    #region Static Variables

    public static readonly HistoryMenuDirection Back = new(name: "back", MenuLabel.NoEarlierPages, history => history.Back);

    public static readonly HistoryMenuDirection Forward = new(name: "forward", MenuLabel.NoLaterPages, history => history.Forward);

    public static IReadOnlyList<HistoryMenuDirection> All { get; } = [Back, Forward];

    #endregion

    #region Variables

    public string Name { get; }

    /// What the menu says when there is no page that way.
    public MenuLabel EmptyLabel { get; }

    /// The pages that way, nearest first.
    private readonly Func<PageHistoryList, IReadOnlyList<PageHistoryEntry>> entries;

    #endregion

    #region Constructors

    private HistoryMenuDirection(string name, MenuLabel emptyLabel,
        Func<PageHistoryList, IReadOnlyList<PageHistoryEntry>> entries) {
        Name = name;
        EmptyLabel = emptyLabel;
        this.entries = entries;
    }

    #endregion

    #region Actions - Lookup

    public static HistoryMenuDirection? Named(string? name) => All.FirstOrDefault(direction => direction.Name == name);

    /// The pages of `history` this way, nearest first.
    internal IReadOnlyList<PageHistoryEntry> Entries(PageHistoryList history) => entries(history);

    #endregion
}
