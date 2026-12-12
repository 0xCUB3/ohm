namespace OhmKernel.Contracts;

#region Workspaces

/// A workspace's own members now read as these: the Space a launch opens,
/// whether the session is still the disposable first-install seed, and the Space
/// deletions under way on this device.
public sealed record WorkspaceChanged(Guid WorkspaceId, Guid? DefaultSpaceId, bool IsDisposableSeed,
    IReadOnlyList<SpaceDeletionState> SpaceDeletions) : Change;

/// A workspace left this device, and its windows with it.
public sealed record WorkspaceClosed(Guid WorkspaceId) : Change;

/// A workspace joined this device: its kind and the whole session it holds.
/// Every later change to that session names <see cref="WorkspaceId"/>.
public sealed record WorkspaceOpened(Guid WorkspaceId, WorkspaceKind Kind, SessionState Session) : Change {
    #region Variables

    public SessionState Session { get; init; } = Session.Presented();

    #endregion
}

#endregion

#region Spaces

/// This process's access to one Space's profile: whether it holds the grant
/// that unlocking gives, and whether a request to unlock it is waiting on the
/// device owner. A Space that asks for authentication shows only while its
/// profile is unlocked; one that opens freely always shows.
public sealed record SpaceLockChanged(Guid SpaceId, Guid ProfileId, bool IsUnlocked, bool IsAuthenticating) : Change;

/// A Space's settings now read as <see cref="Settings"/>.
public sealed record SpaceSettingsChanged(Guid WorkspaceId, Guid SpaceId, SpaceSettings Settings) : Change;

/// The tabs and outline as a Sub-Space shows them with the group's shared pins.
public sealed record SharedPinSidebar(IReadOnlyList<TabState> Tabs, SidebarOutline Sidebar);

/// A retained Sub-Space's view of its tabs and sidebar changed.
public sealed record SharedPinsChanged(Guid WorkspaceId, Guid SpaceId, SharedPinSidebar? SharedPins) : Change;

#endregion

#region Tabs

/// A command made <see cref="CopyTabId"/> as a copy of <see cref="SourceTabId"/>,
/// so the copy shows the image the platform keeps for its source.
public sealed record TabCopied(Guid WorkspaceId, Guid SourceTabId, Guid CopyTabId) : Change;

/// The core decided which image a tab shows. When <see cref="Adopts"/> it
/// wears the image <see cref="PageId"/> reported, or with no page the one the
/// issuer of its command offered; otherwise it wears none. The image bytes stay
/// with the platform.
public sealed record TabFaviconAssigned(Guid WorkspaceId, Guid TabId, bool Adopts, Guid? PageId) : Change;

/// What becomes of the image the platform keeps for the page at a tab's
/// saved address.
public enum TabSavedImageChange {
    /// The image the tab wears now is its saved page's: the tab is leaving its
    /// saved address, or the page it shows became that address.
    Keep,
    /// The tab returned to its saved address and wears its saved page's image
    /// again, or none.
    Restore
}

/// The core decided what becomes of the image the platform keeps for the
/// page at tab <see cref="TabId"/>'s saved address, the page whose favicon address
/// is <see cref="FaviconUrl"/>. On <see cref="TabSavedImageChange.Keep"/> the image
/// the tab wears now is kept for that address, and none is kept without one. On
/// <see cref="TabSavedImageChange.Restore"/> the tab wears the image kept for that
/// address, or none when the image kept is another address's or none is kept, so
/// it never wears the page it left. The platform keeps the image with the tab's
/// own and never syncs it.
public sealed record TabSavedImageChanged(Guid WorkspaceId, Guid TabId, TabSavedImageChange Change, string? FaviconUrl) : Change;

/// The saved or pinned tab `TabId` put its page away, as window `WindowId`
/// asked. The platform that hosts the tab's page for that window lets it go,
/// keeping what brings it back when `KeepsState`; otherwise the tab returned
/// to its saved address and nothing of its page is kept.
public sealed record TabPagePutAway(Guid WorkspaceId, Guid WindowId, Guid SpaceId, Guid TabId, bool KeepsState) : Change;

/// An import placed these tabs, open or archived, each from a tab of the Spaces
/// it brought, so each wears the image its importer holds for the tab it came
/// from.
public sealed record TabsImported(Guid WorkspaceId, IReadOnlyList<ImportedTab> Tabs) : Change;

/// A tab the window `TabsOpened` names opened in `SpaceId`.
public sealed record OpenedTab(Guid SpaceId, Guid TabId);

/// A command of window `WindowId` opened `Tabs`, in the order it opened them:
/// new tabs, copies and closed tabs brought back, never tabs that only moved
/// and never the tabs an import placed. That window can bring the one it
/// cares about into view.
public sealed record TabsOpened(Guid WorkspaceId, Guid WindowId, IReadOnlyList<OpenedTab> Tabs) : Change;

/// A Quick Window's or Peek's page, `PageId`, became the tab `TabId`. When
/// `AdoptsPage`, the tab takes the live page, which the platform moves to the
/// tab's window; otherwise the page goes and the tab opens its own.
public sealed record TransientPagePromoted(Guid WorkspaceId, Guid PageId, Guid TabId, bool AdoptsPage) : Change;

#endregion

#region Organization

/// A Space's sidebar lists changed. Each list in <see cref="Lists"/> replaces the list of
/// its section's top level, or of its folder's inside, and the lists of
/// <see cref="RemovedFolderIds"/> are gone with their folders. Every other list is as it
/// was. A Space that arrives whole carries its whole outline instead.
public sealed record SidebarChanged(Guid WorkspaceId, Guid SpaceId, IReadOnlyList<SidebarList> Lists,
    IReadOnlyList<Guid> RemovedFolderIds) : Change;

/// A Space's split metadata now reads as <see cref="Groups"/>.
public sealed record SplitGroupsChanged(Guid WorkspaceId, Guid SpaceId, IReadOnlyList<SplitGroupState> Groups) : Change;

#endregion

#region Preferences

/// A workspace's app-wide preferences now read as <see cref="Preferences"/>,
/// or as none before they are imported.
public sealed record AppPreferencesChanged(Guid WorkspaceId, AppPreferences? Preferences) : Change;

#endregion
