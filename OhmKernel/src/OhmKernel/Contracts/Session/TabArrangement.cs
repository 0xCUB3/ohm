using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// An order a person puts a Space's open tabs in, as Safari's Arrange Tabs By
/// menu does. An arrangement travels as its index in `All`, so `All` is
/// append-only.
public sealed class TabArrangement {
    #region Static Variables

    public static readonly TabArrangement ByTitle = new(name: "title", title: "Title", symbol: "textformat", key: tab => tab.DisplayTitle);

    /// By site, without the `www.` in front of it. A tab with no page comes
    /// last, and tabs of one site go by title.
    public static readonly TabArrangement ByWebsite = new(name: "website", title: "Website", symbol: "globe", key: tab => tab.Site);

    public static IReadOnlyList<TabArrangement> All { get; } = [ByTitle, ByWebsite];

    #endregion

    #region Variables

    private readonly Func<BrowserTab, string?> key;

    public string Name { get; }

    /// What the Arrange Tabs By menu calls it.
    [Localized]
    public string Title { get; }

    public string Symbol { get; }

    #endregion

    #region Constructors

    private TabArrangement(string name, string title, string symbol, Func<BrowserTab, string?> key) {
        Name = name;
        Title = title;
        Symbol = symbol;
        this.key = key;
    }

    #endregion

    #region Actions - Ordering

    /// `runs` in this order, each placed by its first tab. Tabs that tie keep
    /// the order they had.
    internal IReadOnlyList<IReadOnlyList<BrowserTab>> Order(IEnumerable<IReadOnlyList<BrowserTab>> runs) => [.. runs
        .OrderBy(run => key(run[0]) is null)
        .ThenBy(run => key(run[0]), StringComparer.CurrentCultureIgnoreCase)
        .ThenBy(run => run[0].DisplayTitle, StringComparer.CurrentCultureIgnoreCase)];

    #endregion
}
