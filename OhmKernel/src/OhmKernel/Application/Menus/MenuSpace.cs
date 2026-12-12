using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// The Space a menu acts in, the workspace that holds it and the window that
/// asked, read once for one answer or one choice. A menu asks it whether the
/// session would take an intent, so a row is enabled by the rule that would
/// decide it.
internal sealed class MenuSpace {
    #region Static Variables

    /// The identities an intent a menu only checks draws for the records it
    /// would make, which are never used; a chosen row draws the core's own.
    internal static IIdSource CheckIds { get; } = new SystemIdSource();

    #endregion

    #region Variables

    /// The app the menu reads.
    internal OhmApp App { get; }

    /// The workspace that holds the Space.
    internal NativeSessionAuthority Workspace { get; }

    /// The workspace's session as the menu read it.
    internal SessionState Session { get; }

    /// The Space as its sidebar shows it.
    internal SpaceState Space { get; }

    /// The window that asked, when one did.
    internal Guid? WindowId { get; }

    internal Guid WorkspaceId => Workspace.WorkspaceId;

    internal DevicePlatform Platform => App.Device.Platform;

    /// Whether the Space is a private window's.
    internal bool IsPrivate => Workspace.IsPrivateBrowsing;

    /// Whether this process may not show the Space until the device owner
    /// unlocks it.
    internal bool IsLocked => Workspace.IsLocked(Space);

    /// Whether the Space is being deleted.
    internal bool IsDeleting => Session.PendingDeletion(Space.Id) is not null;

    /// The tab the window that asked shows in the Space, or null.
    internal Guid? ShownTabId {
        get {
            if (WindowId is not { } windowId || App.Device.OpenWindow(windowId) is not { } window) return null;
            lock (App.Device.Gate) return window.Tab(Space.Id);
        }
    }

    /// The other Spaces a tab or folder may move to, unlocked and staying,
    /// in runs that share a group, as a "Move to Space" menu lists them.
    internal IReadOnlyList<IReadOnlyList<SpaceState>> Destinations => SessionState.GroupedSpaces(
        [.. Session.StayingSpaces.Where(space => space.Id != Space.Id && !Workspace.IsLocked(space))]);

    #endregion

    #region Constructors

    private MenuSpace(OhmApp app, NativeSessionAuthority workspace, SessionState session, SpaceState space, Guid? windowId) {
        App = app;
        Workspace = workspace;
        Session = session;
        Space = space;
        WindowId = windowId;
    }

    #endregion

    #region Actions - Reading

    /// The Space `spaceId` of the workspace `workspaceId` when it stays and
    /// is unlocked, as a sidebar's menus act on it; otherwise null.
    internal static MenuSpace? Unlocked(OhmApp app, Guid workspaceId, Guid? windowId, Guid spaceId) =>
        Kept(app, workspaceId, windowId, spaceId) is { IsLocked: false, IsDeleting: false } space ? space : null;

    /// The Space `spaceId` of the workspace `workspaceId` while the session
    /// holds it, locked or being deleted too, as Settings lists it; otherwise
    /// null.
    internal static MenuSpace? Kept(OhmApp app, Guid workspaceId, Guid? windowId, Guid spaceId) {
        if (app.Device.Attached(workspaceId) is not { } workspace) return null;
        var session = workspace.Current;
        return session.ViewedSpace(spaceId) is { } space ? new(app, workspace, session, space, windowId) : null;
    }

    /// The rule that would refuse `intent` now, or null when the session
    /// would take it.
    internal Rejection? Refusal(SessionIntent intent) => Device.Refusal(Workspace, intent, App.Clock.Now, App.Pages);

    /// Whether the session would take `intent` now.
    internal bool Allows(SessionIntent intent) => Refusal(intent) is null;

    #endregion
}
