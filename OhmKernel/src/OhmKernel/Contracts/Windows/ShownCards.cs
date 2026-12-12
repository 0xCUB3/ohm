namespace OhmKernel.Contracts;

/// The tabs a window's content shows side by side in one Space, in column
/// order: the members of the split that holds the tab the window shows
/// there, with that split's id, or the tab alone with none.
public sealed record ShownCards(Guid SpaceId, IReadOnlyList<Guid> TabIds, Guid? SplitGroupId) {
    #region Static Variables

    /// The most members a split's compact deck of icons draws.
    private const int DeckLimit = 3;

    #endregion

    #region Variables

    /// Whether Clear Other Tabs in this window would archive a tab of the
    /// Space: its open tabs list a row, and clearing them while keeping the
    /// tab the window shows, with the rest of its split, leaves one to
    /// archive, as `ClearCurrentTabs` reads them when it clears.
    [Resolved]
    public bool CanClearOthers => ClearsOthers;

    /// The members of the shown split that its compact deck of icons draws,
    /// in the order they paint, the last on top: the first `DeckLimit`, with
    /// the shown tab in place of the last of them when it is not among them,
    /// and the shown tab moved last. Empty for a tab shown alone.
    [Resolved]
    public IReadOnlyList<Guid> FocusedDeck => Deck;

    /// The settled column shares the shell draws for the shown split, in the
    /// order of `TabIds`: normalized saved shares when valid, equal shares
    /// when none are saved, and empty for a tab shown alone.
    [Resolved]
    public IReadOnlyList<double> ColumnShares => SettledShares;

    /// Cards whose pages the person unloaded without changing the selection.
    [Resolved]
    public IReadOnlyList<Guid> HeldUnloadedTabIds => HeldUnloaded;

    /// The value `CanClearOthers` publishes, set by the window that shows
    /// the cards.
    internal bool ClearsOthers { get; init; }

    /// The members `FocusedDeck` publishes, set by the window that shows the
    /// cards. Owned when set.
    internal IReadOnlyList<Guid> Deck {
        get;
        init => field = [.. value];
    } = [];

    /// The shares `ColumnShares` publishes, set by the window that shows the
    /// cards. Owned when set.
    internal IReadOnlyList<double> SettledShares {
        get;
        init => field = [.. value];
    } = [];

    internal IReadOnlyList<Guid> HeldUnloaded { get; init; } = [];

    #endregion

    #region Actions - Deck

    /// The members of a split's compact deck when `focused` is the member a
    /// window shows: the first `DeckLimit` of `members`, in order, with
    /// `focused` in place of the last of them when it is not among them, and
    /// moved last. As the Mac's `BrowserSidebarSplitGroupIconDeck` orders them.
    internal static IReadOnlyList<Guid> Decked(IReadOnlyList<Guid> members, Guid focused) {
        List<Guid> deck = [.. members.Take(DeckLimit)];
        if (!members.Contains(focused)) return deck;
        if (!deck.Contains(focused)) {
            if (deck.Count == 0) deck.Add(focused);
            else deck[^1] = focused;
        }
        deck.Remove(focused);
        deck.Add(focused);
        return deck;
    }

    #endregion

    #region Actions - Equality

    public bool Equals(ShownCards? other) => other is not null && SpaceId == other.SpaceId
        && TabIds.SequenceEqual(other.TabIds) && SplitGroupId == other.SplitGroupId
        && ClearsOthers == other.ClearsOthers && Deck.SequenceEqual(other.Deck)
        && SettledShares.SequenceEqual(other.SettledShares) && HeldUnloaded.SequenceEqual(other.HeldUnloaded);

    public override int GetHashCode() => HashCode.Combine(SpaceId, TabIds.Count, SplitGroupId, ClearsOthers, SettledShares.Count);

    #endregion
}
