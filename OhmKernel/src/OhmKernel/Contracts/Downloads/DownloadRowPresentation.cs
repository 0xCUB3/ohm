namespace OhmKernel.Contracts;

/// What one download row shows, resolved from its record and platform
/// capabilities: file kind, phase icon and tone, transfer status and metrics
/// as text each platform resolves, its accessibility label and summary, and
/// the actions and finished-file destinations it offers. Matches the Mac's
/// `BrowserDownloadRowPresentation` and `BrowserUtilityDownloadRow`.
public sealed record DownloadRowPresentation(
    DownloadState Download,
    DownloadFileKind FileKind,
    string? PhaseSymbol,
    StatusTone? PhaseTone,
    UtilityText StatusText,
    UtilityText PrimaryText,
    UtilityText? SecondaryText,
    bool PrimaryNeedsAttention,
    bool SecondaryNeedsAttention,
    bool AllowsInlineLayout,
    UtilityText AccessibilityLabel,
    UtilityText AccessibilitySummary,
    DownloadRowAction? SecondaryAction,
    DownloadRowAction PrimaryAction,
    IReadOnlyList<DownloadDestination> FinishedDestinations,
    DownloadDestination? PrimaryDestination) {
    #region Static Variables

    /// The narrowest row that keeps the transfer metrics and secondary line on
    /// one line, matching `BrowserDownloadRowPresentation.inlineMinimumWidth`.
    public const double InlineMinimumWidth = 360;

    #endregion

    #region Variables

    /// A finished file's only destination is its row's direct action.
    [Resolved]
    public DownloadDestination? DirectFinishedDestination => FinishedDestinations.Count == 1 ? FinishedDestinations[0] : null;

    #endregion

    #region Actions - Presentation

    /// Resolves what a row shows for `download` on `platform`.
    internal static DownloadRowPresentation Of(DownloadState download, DevicePlatform platform) {
        ArgumentNullException.ThrowIfNull(download);
        ArgumentNullException.ThrowIfNull(platform);

        var phase = download.Phase;
        var telemetry = download.Telemetry;
        var sizes = platform.Downloads.ByteSizeStyle;
        bool isActivelyDownloading = phase.IsTransferring && !telemetry.IsPaused;
        UtilityText statusText = phase.IsTransferring && telemetry.IsPaused
            ? new UtilityLabelText(UtilityLabel.Paused)
            : StatusTextOf(download);
        bool showsMetrics = telemetry.BytesReceived > 0 || telemetry.TotalBytes is not null || phase.IsComplete;
        bool showsStatusBeside = showsMetrics && !isActivelyDownloading;

        UtilityText? rate = isActivelyDownloading && telemetry.BytesPerSecond is { } bytesPerSecond
            ? new UtilityByteSizeText((long)Math.Round(bytesPerSecond, MidpointRounding.AwayFromZero), sizes)
            : null;
        UtilityText? remaining = isActivelyDownloading && telemetry.EstimatedTimeRemaining is { } seconds
            ? new UtilityDurationText(TimeSpan.FromSeconds(seconds), DurationTextStyle.AbbreviatedRemaining)
            : null;
        UtilityText? rateLine = rate is null ? null : new UtilityFormattedText(UtilityLabel.TransferRate, rate);
        UtilityText? remainingLine = remaining is null ? null : new UtilityFormattedText(UtilityLabel.TimeRemaining, remaining);
        UtilityText? rateAndRemainingLine = rate is null || remaining is null
            ? null
            : new UtilityPairText(UtilityLabel.TransferRateAndTimeRemaining, rate, remaining);

        IReadOnlyList<UtilityText> metrics = showsMetrics ? MetricsOf(download, sizes) : [];
        UtilityText? secondaryText = rateAndRemainingLine ?? rateLine ?? remainingLine
            ?? (showsStatusBeside ? statusText : null);

        var summary = new List<UtilityText> { statusText };
        summary.AddRange(metrics);
        if (rate is not null) {
            summary.Add(new UtilityFormattedText(UtilityLabel.TransferRateSpoken, rate));
        }
        if (remainingLine is not null) {
            summary.Add(remainingLine);
        }

        bool isFinished = DownloadDestination.Reaches(download);
        var primaryDestination = isFinished ? platform.PrimaryDownloadDestination : null;

        return new(
            download,
            DownloadFileKind.ForFilename(download.Filename),
            phase.Symbol,
            phase.IconTone,
            statusText,
            showsMetrics ? new UtilityJoinedText(TextJoinStyle.MiddleDot, metrics) : statusText,
            secondaryText,
            PrimaryNeedsAttention: !showsMetrics && phase.NeedsAttention,
            SecondaryNeedsAttention: secondaryText is not null && rate is null && remaining is null && phase.NeedsAttention,
            AllowsInlineLayout: secondaryText is not null && !phase.NeedsAttention,
            AccessibilityLabel: primaryDestination is null
                ? new UtilityLiteralText(download.Filename)
                : new UtilityDownloadDestinationText(primaryDestination),
            new UtilityJoinedText(TextJoinStyle.Comma, summary),
            DownloadRowAction.Beside.FirstOrDefault(action => action.IsOfferedFor(download)),
            phase.PrimaryAction,
            DownloadDestination.Offered(download, platform),
            primaryDestination);
    }

    /// The words search matches for `download`'s status: the phase's title,
    /// why the record stopped, or its own message.
    internal static string? SearchedStatusOf(DownloadState download) =>
        download.Phase.Title ?? download.Failure?.Message ?? download.Message;

    /// The phase's title, or for a phase without one, why the record stopped
    /// in its localized words, else its own message. Matches
    /// `BrowserDownloadRowPresentation.status(of:)`.
    private static UtilityText StatusTextOf(DownloadState download) =>
        PhaseTitleOf(download.Phase) ?? FailureMessageOf(download.Failure) ?? new UtilityLiteralText(download.Message ?? "");

    private static UtilityText? PhaseTitleOf(DownloadPhase phase) =>
        phase.Title is null ? null : new UtilityDownloadPhaseText(phase);

    private static UtilityText? FailureMessageOf(DownloadFailure? failure) =>
        failure is null ? null : new UtilityDownloadFailureText(failure);

    /// What the transfer has received, and of its whole size where that is
    /// known: the row's first line joins them, "1.2 MB of 5 MB · 24%", and the
    /// accessibility summary speaks each as a part of its own.
    private static IReadOnlyList<UtilityText> MetricsOf(DownloadState download, ByteSizeStyle sizes) {
        var received = new UtilityByteSizeText(download.Telemetry.BytesReceived, sizes);
        if (download.Telemetry.TotalBytes is not { } totalBytes) {
            return [new UtilityFormattedText(UtilityLabel.BytesDownloaded, received)];
        }
        return [
            new UtilityPairText(UtilityLabel.BytesOfTotal, received, new UtilityByteSizeText(totalBytes, sizes)),
            new UtilityNumberText(download.Progress, NumberTextStyle.WholePercent)
        ];
    }

    #endregion
}
