using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A filter of a utility list. Archive filters mirror `ArchiveFilterGroup`,
/// History filters check visit recency against the person's local calendar, and
/// Downloads filters ask each download's `DownloadPhase`. Matches the Mac's
/// `BrowserUtilityListFilter`. `All` is append-only, since a filter travels as
/// its index.
public sealed class UtilityFilter {
    #region Static Variables

    public static readonly UtilityFilter Everything = new(name: "all", title: "All", symbol: "line.3.horizontal.decrease",
        passes: (_, _) => true);

    public static readonly UtilityFilter ArchiveClosed = ForArchive(ArchiveFilterGroup.Closed);
    public static readonly UtilityFilter ArchiveAutomatic = ForArchive(ArchiveFilterGroup.Automatic);
    public static readonly UtilityFilter ArchiveSynced = ForArchive(ArchiveFilterGroup.Synced);
    public static readonly UtilityFilter ArchiveQuickWindow = ForArchive(ArchiveFilterGroup.QuickWindow);

    public static readonly UtilityFilter HistoryToday = new(name: "history.today", title: "Today", symbol: "calendar",
        passes: (entry, calendar) => entry.HistoryVisitedAt is { } visited && calendar.IsSameDay(visited));
    public static readonly UtilityFilter HistoryPastWeek = new(name: "history.pastWeek", title: "Past Week",
        symbol: "calendar.badge.clock",
        passes: (entry, calendar) => entry.HistoryVisitedAt is { } visited && visited >= calendar.PastWeekCutoff);
    public static readonly UtilityFilter HistoryPastMonth = new(name: "history.pastMonth", title: "Past Month",
        symbol: "calendar.badge.clock",
        passes: (entry, calendar) => entry.HistoryVisitedAt is { } visited && visited >= calendar.PastMonthCutoff);

    public static readonly UtilityFilter DownloadsInProgress = ForDownloadPhase(name: "downloads.inProgress", title: "In Progress",
        symbol: "arrow.down.circle", matches: phase => phase.IsLive);
    public static readonly UtilityFilter DownloadsFinished = ForDownloadPhase(name: "downloads.finished", title: "Finished",
        symbol: "checkmark.circle.fill", matches: phase => phase.IsComplete);
    public static readonly UtilityFilter DownloadsNeedsAttention = ForDownloadPhase(name: "downloads.needsAttention",
        title: "Needs Attention", symbol: "exclamationmark.triangle.fill", matches: phase => phase.NeedsAttention);

    internal static IReadOnlyList<UtilityFilter> Archive { get; } =
        [ArchiveClosed, ArchiveAutomatic, ArchiveSynced, ArchiveQuickWindow];

    internal static IReadOnlyList<UtilityFilter> History { get; } = [HistoryToday, HistoryPastWeek, HistoryPastMonth];

    internal static IReadOnlyList<UtilityFilter> Downloads { get; } =
        [DownloadsInProgress, DownloadsFinished, DownloadsNeedsAttention];

    public static IReadOnlyList<UtilityFilter> All { get; } = [
        Everything,
        ArchiveClosed, ArchiveAutomatic, ArchiveSynced, ArchiveQuickWindow,
        HistoryToday, HistoryPastWeek, HistoryPastMonth,
        DownloadsInProgress, DownloadsFinished, DownloadsNeedsAttention
    ];

    #endregion

    #region Variables

    private readonly Func<UtilityEntry, UtilityCalendar, bool> passes;

    public string Name { get; }

    [Localized]
    public string Title { get; }

    /// The SF Symbol beside the filter's title.
    public string Symbol { get; }

    #endregion

    #region Constructors

    private UtilityFilter(string name, string title, string symbol, Func<UtilityEntry, UtilityCalendar, bool> passes) {
        Name = name;
        Title = title;
        Symbol = symbol;
        this.passes = passes;
    }

    #endregion

    #region Actions - Lookup

    public static UtilityFilter? Named(string? name) => All.FirstOrDefault(filter => filter.Name == name);

    #endregion

    #region Actions - Filtering

    /// Whether the list includes `entry` under `calendar`.
    internal bool Includes(UtilityEntry entry, UtilityCalendar calendar) => passes(entry, calendar);

    private static UtilityFilter ForArchive(ArchiveFilterGroup group) => new(
        name: $"archive.{group.Name}",
        title: group.Title,
        symbol: group.Symbol,
        passes: (entry, _) => entry.ArchiveFilterGroup == group);

    private static UtilityFilter ForDownloadPhase(string name, string title, string symbol, Func<DownloadPhase, bool> matches) => new(
        name: name,
        title: title,
        symbol: symbol,
        passes: (entry, _) => entry.DownloadPhase is { } phase && matches(phase));

    #endregion

    #region Actions - Menus

    /// The row of `surface`'s filter menu in `scope`'s Space that shows only
    /// what this filter keeps, checked while it is `current`, the filter the
    /// list shows.
    internal MenuRow Row(MenuSpace scope, UtilitySurface surface, UtilityFilter current) => new MenuToggleRow(
        new MenuUtilityFilterTitle(this), new SymbolMenuIcon(Symbol),
        new UtilityFilterMenuChoice(scope.WorkspaceId, scope.Space.Id, surface, this), IsChecked: this == current);

    /// Asks the platform to show only what this filter keeps in `surface`'s
    /// list, while the surface offers it.
    internal void Run(UtilitySurface surface, MenuTurn turn) {
        if (surface.Filters.Contains(this)) turn.Request(new ChooseUtilityFilter(surface, this));
    }

    #endregion
}
