using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Reconciles the sidebar's window-independent widget deck. Like
/// BrowserSidebarWidgetRuntime, it selects the latest arrival, otherwise
/// keeps the selected card until it leaves or the person chooses another.
public sealed record SidebarWidgets(DevicePlatform Platform, bool IsPrivate, AppPreferences Preferences,
    IReadOnlyList<SidebarWidgetMedia> Media, SidebarWidgetUpdate? Update, IReadOnlyList<string> PreviousInsertions,
    string? SelectedId, string? RequestedId) : StandaloneQuery<SidebarWidgetDeck> {
    #region Actions - Answering

    internal override SidebarWidgetDeck Answer(StandaloneContext context) {
        if (IsPrivate || !Platform.Sidebar.SupportsWidgets) return new([], [], null);

        var cards = new List<(int Order, ulong Ordinal, SidebarWidgetCard Card)>();
        var updates = SidebarWidgetKind.SoftwareUpdate;
        if (Platform.Updates.SupportsSoftwareUpdates && Update is { Hidden: false } update
            && update.Step.WidgetStatus is { } status)
            cards.Add((updates.Order, 0, UpdateCard(updates, update, status)));

        var media = SidebarWidgetKind.NowPlaying;
        if (media.IsEnabled(Preferences)) {
            foreach (var session in Media.Where(session => !session.Dismissed))
                cards.Add((media.Order, session.Ordinal, MediaCard(media, session)));
        }

        var ordered = cards.OrderBy(entry => entry.Order).ThenBy(entry => entry.Ordinal)
            .ThenBy(entry => entry.Card.Id, StringComparer.Ordinal).Select(entry => entry.Card).ToArray();
        var visible = ordered.Select(card => card.Id).ToHashSet(StringComparer.Ordinal);
        var previouslyVisible = PreviousInsertions.ToHashSet(StringComparer.Ordinal);
        var arrivals = cards.Where(entry => !previouslyVisible.Contains(entry.Card.Id))
            .OrderBy(entry => entry.Ordinal).ThenBy(entry => entry.Card.Id, StringComparer.Ordinal)
            .Select(entry => entry.Card.Id).ToArray();
        var insertions = PreviousInsertions.Where(visible.Contains).Concat(arrivals).ToArray();
        var selected = RequestedId is { } requested && visible.Contains(requested) ? requested
            : arrivals.LastOrDefault()
                ?? (SelectedId is { } current && visible.Contains(current) ? current : insertions.LastOrDefault());
        return new(ordered, insertions, selected);
    }

    private static SidebarWidgetCard MediaCard(SidebarWidgetKind kind, SidebarWidgetMedia media) {
        string owner = Text(media.OwnerTitle) ?? "Media tab";
        string? title = Text(media.Title);
        string detail = string.Join(" · ", new[] { Text(media.Artist), Text(media.Album) }.OfType<string>());
        var transport = new List<SidebarWidgetAction>();
        if (media.Actions.Contains(MediaSessionAction.PreviousTrack)) transport.Add(SidebarWidgetAction.PreviousTrack);
        if (media.Playback == MediaPlaybackState.Playing && media.Actions.Contains(MediaSessionAction.Pause))
            transport.Add(SidebarWidgetAction.Pause);
        else if (media.Actions.Contains(MediaSessionAction.Play))
            transport.Add(SidebarWidgetAction.Play);
        if (media.Actions.Contains(MediaSessionAction.NextTrack)) transport.Add(SidebarWidgetAction.NextTrack);
        var mute = media.Playback == MediaPlaybackState.None ? null
            : media.Muted ? SidebarWidgetAction.Unmute : SidebarWidgetAction.Mute;
        return new($"{kind.Name}:{media.PageId:D}:{media.Ordinal}", SettingsItem.ShowsNowPlaying.Title,
            SidebarWidgetAction.HideNowPlaying, new(media.PageId, media.Document, owner,
                title ?? "Media from this tab", detail.Length == 0 ? "Media from this tab" : detail,
                $"Show tab {owner}", $"Show tab playing {title ?? Text(media.OwnerTitle) ?? "Untitled media"}",
                mute, transport), null);
    }

    private static SidebarWidgetCard UpdateCard(SidebarWidgetKind kind, SidebarWidgetUpdate update, string status) {
        var step = update.Step;
        var buttons = new List<SidebarWidgetAction>();
        if (update.CanSkip && step.WidgetUsesReleaseTitle) buttons.Add(SidebarWidgetAction.SkipUpdate);
        if (step.WidgetAction is { } action) buttons.Add(action);
        string? versionLine = (update.Version, update.Build) switch {
            ( { } version, { } build) when version != build => $"Version {version} · Build {build}",
            ( { } version, _) => $"Version {version}",
            (_, { } build) => $"Build {build}",
            _ => null
        };
        return new($"{kind.Name}:{update.Build ?? update.Version ?? "available"}", "Ohm software update",
            step.WidgetCanHide ? SidebarWidgetAction.HideUpdate : null, null,
            new(step.WidgetUsesReleaseTitle ? Text(update.Title) ?? "Ohm Update" : step.Title, versionLine,
                status, step.WidgetShowsMessage ? update.Message : null, step.IsWorking,
                step.IsTransferring ? update.Progress : null,
                update.Version is null ? null : SidebarWidgetAction.OpenReleaseNotes, buttons));
    }

    private static string? Text(string? value) => string.IsNullOrWhiteSpace(value) ? null : value.Trim();

    #endregion
}
