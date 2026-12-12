namespace OhmKernel.Contracts;

/// What a Space's downloads badge and Common Lists button show, resolved from
/// its profile's downloads: unseen count, aggregate transferring progress,
/// danger tint, the Downloads destination's dynamic symbol, how many downloads
/// there are, and the button's accessibility value open and closed. Matches
/// the Mac's `Sequence+DownloadBadge`, `BrowserUtilityFanDestinationButton`
/// and `BrowserSpaceSwitcherCommonListsButton`.
public sealed record DownloadBadgeState(
    int TotalCount,
    int NewCount,
    int DisplayedCount,
    Guid? NewestUnacknowledgedId,
    bool IsTransferring,
    bool HasLive,
    bool NeedsAttention,
    double? Progress,
    bool UsesDangerTint,
    string FanSymbol,
    UtilityText DownloadsCountLabel,
    UtilityText ExpandedAccessibilityValue,
    UtilityText CollapsedAccessibilityValue) {
    #region Static Variables

    private const int MaximumDisplayedCount = 99;
    private const string AttentionSymbol = "exclamationmark.arrow.trianglehead.2.clockwise.rotate.90";
    private const string LiveSymbol = "arrow.down.circle";
    private const string IdleSymbol = "arrow.down.circle.fill";

    #endregion

    #region Actions - Presentation

    /// Resolves the badge summary for one profile's newest-first downloads.
    internal static DownloadBadgeState Of(IEnumerable<DownloadState> downloads) {
        ArgumentNullException.ThrowIfNull(downloads);

        var items = downloads.DistinctBy(download => download.Id).ToList();
        var unacknowledged = items.Where(download => !download.IsAcknowledged).ToList();
        int totalCount = items.Count;
        int newCount = unacknowledged.Count;
        bool isTransferring = items.Any(download => download.Phase.IsTransferring);
        bool hasLive = items.Any(download => download.Phase.IsLive);
        bool needsAttention = items.Any(download => download.Phase.NeedsAttention);

        string fanSymbol = needsAttention ? AttentionSymbol : hasLive ? LiveSymbol : IdleSymbol;
        IReadOnlyList<UtilityText> unseen = newCount > 0
            ? [new UtilityCountText(UtilityLabel.NewDownloadsCount, newCount)]
            : [];

        return new(
            totalCount,
            newCount,
            Math.Min(newCount, MaximumDisplayedCount),
            unacknowledged.FirstOrDefault()?.Id,
            isTransferring,
            hasLive,
            needsAttention,
            AggregateProgress(items),
            UsesDangerTint: needsAttention,
            fanSymbol,
            new UtilityCountText(UtilityLabel.DownloadsCount, totalCount),
            ExpandedAccessibilityValue: new UtilityJoinedText(TextJoinStyle.Comma,
                [new UtilityLabelText(UtilityLabel.Expanded), .. unseen]),
            CollapsedAccessibilityValue: new UtilityJoinedText(TextJoinStyle.Comma,
                [new UtilityLabelText(UtilityLabel.Collapsed), .. unseen]));
    }

    /// How far the transferring downloads are together, to the nearest
    /// hundredth, or null while none transfers or any lacks a known total size.
    /// Matches `Sequence<DownloadState>.notificationProgress`.
    internal static double? AggregateProgress(IEnumerable<DownloadState> items) {
        var transferring = items.Where(download => download.Phase.IsTransferring).Select(download => download.Telemetry).ToList();
        if (transferring.Count == 0 || transferring.Any(telemetry => telemetry.TotalBytes is null)) return null;
        double total = transferring.Sum(telemetry => (double)telemetry.TotalBytes!.Value);
        if (total <= 0) return null;
        double received = transferring.Sum(telemetry => (double)telemetry.BytesReceived);
        return Math.Round(received / total * 100.0, MidpointRounding.AwayFromZero) / 100.0;
    }

    #endregion
}
