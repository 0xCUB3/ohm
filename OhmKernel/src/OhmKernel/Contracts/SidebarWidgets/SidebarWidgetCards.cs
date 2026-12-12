namespace OhmKernel.Contracts;

/// Accepted media publication for a resident tab in a non-private workspace.
public sealed record SidebarWidgetMedia(Guid PageId, string Document, ulong Ordinal, string? OwnerTitle,
    string? Title, string? Artist, string? Album, MediaPlaybackState Playback, bool Muted,
    IReadOnlyList<MediaSessionAction> Actions, bool Dismissed);

/// Update facts supplied by the installation's updater. A null snapshot means
/// the updater has no phase to present.
public sealed record SidebarWidgetUpdate(UpdateStep Step, string? Title, string? Version, string? Build,
    string? Message, double? Progress, bool Hidden, bool CanSkip);

/// A card in the window's deck. Artwork stays with the engine publication it
/// arrived on, identified by the playing page and document.
public sealed record SidebarWidgetCard(string Id, string Label, SidebarWidgetAction? Corner,
    NowPlayingWidgetCard? Media, SoftwareUpdateWidgetCard? Update);

public sealed record NowPlayingWidgetCard(Guid PageId, string Document, string OwnerTitle, string Title,
    string Detail, string OwnerLabel, string MediaLabel, SidebarWidgetAction? Mute,
    IReadOnlyList<SidebarWidgetAction> Transport);

public sealed record SoftwareUpdateWidgetCard(string Title, string? VersionLine, string Status, string? Message,
    bool IsWorking, double? Progress, SidebarWidgetAction? ReleaseNotes, IReadOnlyList<SidebarWidgetAction> Actions);

/// Visible cards in carousel order and their insertion order for the next
/// reconciliation.
public sealed record SidebarWidgetDeck(IReadOnlyList<SidebarWidgetCard> Cards, IReadOnlyList<string> Insertions,
    string? SelectedId);
