using System.Globalization;

namespace OhmKernel.Contracts;

#region Types

/// The session, Space, downloads and platform a utility surface collects from.
internal sealed record UtilityListContext(
    SessionState Session,
    SpaceState Space,
    IReadOnlyList<DownloadState> Downloads,
    DevicePlatform Platform);

#endregion

/// One collected entry before filtering, searching and sectioning. Each factory
/// populates the row and its filter/search facts so neither filtering nor search
/// switches on surface kind.
internal sealed class UtilityEntry {
    #region Static Variables

    private const CompareOptions SearchOptions =
        CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace | CompareOptions.IgnoreWidth;

    #endregion

    #region Variables

    public UtilityListRow Row { get; }
    public DateTimeOffset Date => Row.Date;
    public ArchiveFilterGroup? ArchiveFilterGroup { get; }
    public DateTimeOffset? HistoryVisitedAt { get; }
    public DownloadPhase? DownloadPhase { get; }

    private readonly string primarySearchText;
    private readonly string? secondarySearchText;

    #endregion

    #region Constructors

    private UtilityEntry(UtilityListRow row, string primarySearchText, string? secondarySearchText,
        ArchiveFilterGroup? archiveFilterGroup = null, DateTimeOffset? historyVisitedAt = null,
        DownloadPhase? downloadPhase = null) {
        Row = row;
        this.primarySearchText = primarySearchText;
        this.secondarySearchText = secondarySearchText;
        ArchiveFilterGroup = archiveFilterGroup;
        HistoryVisitedAt = historyVisitedAt;
        DownloadPhase = downloadPhase;
    }

    #endregion

    #region Actions - Building

    public static UtilityEntry FromArchive(ArchivedTabState archived) {
        string? host = HostOf(archived.Tab.Url);
        UtilityText reasonText = new UtilityArchiveReasonText(archived.Reason);
        UtilityText subtitle = host is not null
            ? new UtilityJoinedText(TextJoinStyle.MiddleDot, [reasonText, new UtilityLiteralText(host)])
            : reasonText;
        var row = new ArchiveUtilityRow(
            archived.Tab.Id,
            archived.ArchivedAt,
            archived.Tab.DisplayTitle,
            subtitle,
            archived.Reason.Symbol,
            archived.Reason.Tone,
            new UtilityFormattedText(UtilityLabel.RestoreTab, new UtilityLiteralText(archived.Tab.DisplayTitle)),
            "arrow.uturn.backward",
            archived);
        return new(row, archived.Tab.DisplayTitle, archived.Tab.Url, archiveFilterGroup: archived.Reason.FilterGroup);
    }

    public static UtilityEntry FromHistory(HistoryEntryState entry) {
        string host = HostOf(entry.Url) ?? entry.Url;
        UtilityText subtitle = entry.VisitCount > 1
            ? new UtilityNamedCountText(UtilityLabel.HistoryVisits, new UtilityLiteralText(host), entry.VisitCount)
            : new UtilityLiteralText(host);
        var row = new HistoryUtilityRow(
            entry.Id,
            entry.LastVisitedAt,
            entry.Title,
            subtitle,
            new UtilityFormattedText(UtilityLabel.OpenHistoryEntry, new UtilityLiteralText(entry.Title)),
            "arrow.up.forward",
            entry);
        return new(row, entry.Title, entry.Url, historyVisitedAt: entry.LastVisitedAt);
    }

    public static UtilityEntry FromDownload(DownloadState download, DevicePlatform platform) {
        var row = new DownloadUtilityRow(download.Id, download.CreatedAt, DownloadRowPresentation.Of(download, platform));
        return new(row, download.Filename, DownloadRowPresentation.SearchedStatusOf(download), downloadPhase: download.Phase);
    }

    #endregion

    #region Actions - Search

    /// Whether a diacritic- and case-folded search for trimmed `query` matches
    /// this entry, matching Foundation's `localizedStandardContains`.
    public bool Matches(string query) =>
        query.Length == 0 || ContainsFolded(primarySearchText, query) || ContainsFolded(secondarySearchText, query);

    private static bool ContainsFolded(string? text, string query) =>
        !string.IsNullOrEmpty(text)
        && CultureInfo.InvariantCulture.CompareInfo.IndexOf(text, query, SearchOptions) >= 0;

    private static string? HostOf(string? url) {
        if (string.IsNullOrEmpty(url)) return null;
        if (!Uri.TryCreate(url, UriKind.Absolute, out var uri)) return null;
        return uri.Host.Length > 0 ? uri.Host : null;
    }

    #endregion
}
