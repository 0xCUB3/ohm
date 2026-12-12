using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// What a Space's Archive, History or Downloads list shows for `Surface`,
/// filtered by `Filter` and searched with `SearchText` against the person's
/// local calendar (`Now`, `LocalMidnight`, `UtcOffsetMinutes`), newest first
/// and grouped by time section. History includes the Space group's shared
/// history. A locked Space or one pending deletion yields an empty answer.
/// Refused with `UnknownSpace` for a Space the workspace does not hold.
[RefreshedBy(
    typeof(ArchiveChanged),
    typeof(DownloadUpdated),
    typeof(DownloadsRemoved),
    typeof(HistoryChanged),
    typeof(SpaceLockChanged),
    typeof(SpaceSettingsChanged),
    typeof(SpacesChanged),
    typeof(WorkspaceChanged),
    typeof(WorkspaceClosed),
    typeof(WorkspaceOpened))]
public sealed record UtilityList(
    Guid WorkspaceId,
    Guid SpaceId,
    UtilitySurface Surface,
    UtilityFilter? Filter,
    string SearchText,
    DateTimeOffset Now,
    DateTimeOffset LocalMidnight,
    int UtcOffsetMinutes) : Query<UtilityListAnswer> {
    #region Actions - Answering

    internal override UtilityListAnswer Answer(OhmApp app) {
        ArgumentNullException.ThrowIfNull(Surface);
        ArgumentNullException.ThrowIfNull(SearchText);

        var authority = app.Device.Workspace(WorkspaceId);
        var session = authority.Current;
        var space = session.KnownSpace(SpaceId);
        var activeFilter = Surface.NormalizeFilter(Filter);
        string trimmed = SearchText.Trim();
        var calendar = new UtilityCalendar(Now, LocalMidnight, UtcOffsetMinutes);

        if (authority.IsLocked(space) || session.PendingDeletion(space.Id) is not null) {
            return EmptyAnswer(Surface, activeFilter, trimmed);
        }

        var context = new UtilityListContext(session, space, app.Downloads.Ledger.Items, app.Device.Platform);
        var matched = Surface.Collect(context)
            .Where(entry => entry.Matches(trimmed) && activeFilter.Includes(entry, calendar))
            .OrderByDescending(entry => entry.Date);

        var sections = GroupByTime(matched, calendar);
        if (sections.Count == 0) {
            return EmptyAnswer(Surface, activeFilter, trimmed);
        }
        return new UtilityListSections(Surface, activeFilter, sections);
    }

    private static IReadOnlyList<UtilityListSection> GroupByTime(IEnumerable<UtilityEntry> entries, UtilityCalendar calendar) {
        var headings = new List<UtilityTimeHeading>();
        var rowsById = new Dictionary<string, List<UtilityListRow>>(StringComparer.Ordinal);
        foreach (var entry in entries) {
            var heading = UtilityTimeSection.Of(entry.Date, calendar);
            if (!rowsById.TryGetValue(heading.Id, out var rows)) {
                headings.Add(heading);
                rows = [];
                rowsById[heading.Id] = rows;
            }
            rows.Add(entry.Row);
        }
        return [.. headings.Select(heading => new UtilityListSection(
            heading.Id,
            heading.Section,
            heading.Title,
            heading.SortDate,
            rowsById[heading.Id]))];
    }

    private static UtilityListEmpty EmptyAnswer(UtilitySurface surface, UtilityFilter filter, string trimmedQuery) {
        if (trimmedQuery.Length > 0) {
            return new UtilityListEmpty(
                surface,
                filter,
                "magnifyingglass",
                new UtilityLabelText(UtilityLabel.NoResults),
                new UtilitySurfaceNoResultsText(surface, new UtilityLiteralText(trimmedQuery)));
        }
        UtilityText description = filter == UtilityFilter.Everything
            ? new UtilitySurfaceEmptyDescriptionText(surface)
            : new UtilityLabelText(UtilityLabel.NoFilteredItems);
        return new UtilityListEmpty(surface, filter, surface.Symbol, new UtilitySurfaceEmptyTitleText(surface), description);
    }

    #endregion
}
