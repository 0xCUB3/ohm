namespace OhmKernel.Contracts;

#region Rows

/// One row of a utility list, `Id` naming what it lists and `Date` when it
/// happened: an archived tab, a history visit or a download, each a case of
/// its own. Matches the Mac's `BrowserUtilityListItem`, which
/// `BrowserUtilityListRow` draws.
[ContractUnion(HasVisitor = true)]
public abstract record UtilityListRow(Guid Id, DateTimeOffset Date);

/// An archived tab in the Archive list, which restores the tab: its title,
/// why it was archived and from where, in the reason's symbol and tone.
public sealed record ArchiveUtilityRow(
    Guid Id,
    DateTimeOffset Date,
    string Title,
    UtilityText Subtitle,
    string SubtitleSymbol,
    StatusTone? SubtitleTone,
    UtilityText AccessibilityLabel,
    string TrailingSymbol,
    ArchivedTabState ArchivedTab) : UtilityListRow(Id, Date);

/// A visit in the History list, which opens its page in a new tab: its title,
/// and its host with how often it was visited.
public sealed record HistoryUtilityRow(
    Guid Id,
    DateTimeOffset Date,
    string Title,
    UtilityText Subtitle,
    UtilityText AccessibilityLabel,
    string TrailingSymbol,
    HistoryEntryState HistoryEntry) : UtilityListRow(Id, Date);

/// A download in the Downloads list, as its presentation shows it.
public sealed record DownloadUtilityRow(
    Guid Id,
    DateTimeOffset Date,
    DownloadRowPresentation Presentation) : UtilityListRow(Id, Date);

#endregion

#region Answers

/// One time-grouped section of rows in a utility list, under its heading.
public sealed record UtilityListSection(
    string Id,
    UtilityTimeSection TimeSection,
    UtilityText Title,
    DateTimeOffset SortDate,
    IReadOnlyList<UtilityListRow> Rows);

/// The core's answer for a Space's utility list on `Surface` under the
/// normalized `Filter`: the rows it lists in sections, or what it says when it
/// lists none.
[ContractUnion(HasVisitor = true)]
public abstract record UtilityListAnswer(UtilitySurface Surface, UtilityFilter Filter);

/// The rows a utility list shows, grouped by when, newest first.
public sealed record UtilityListSections(
    UtilitySurface Surface,
    UtilityFilter Filter,
    IReadOnlyList<UtilityListSection> Sections) : UtilityListAnswer(Surface, Filter);

/// What a utility list shows when nothing matches: the symbol, title and
/// description for a search that matches nothing, a filter that leaves
/// nothing, or a surface with nothing to list. Matches the Mac's
/// `BrowserUtilityListEmptyPresentation`.
public sealed record UtilityListEmpty(
    UtilitySurface Surface,
    UtilityFilter Filter,
    string Symbol,
    UtilityText Title,
    UtilityText Description) : UtilityListAnswer(Surface, Filter);

#endregion
