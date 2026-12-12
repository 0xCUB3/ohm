using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

public sealed partial class OhmApp {
    #region Actions - Workspaces

    /// Runs one workspace intent. What it changes joins the pending batch in
    /// the order it happened: a closing workspace's pages, then its windows,
    /// then that it closed; an opening workspace whole, then the tabs its
    /// repair gave a new identity. The caller holds the lock.
    internal void Handle(WorkspaceIntent intent) => intent.Apply(this);

    /// Opens a workspace over `seed`, repaired as the file's session is when
    /// it loads. A tab the repair gave a new identity follows as `TabCopied`
    /// from the tab whose image it wears.
    internal void OpenSeeded(WorkspaceKind kind, SessionState seed) {
        var (session, copies) = Seeded(seed);
        var workspaceId = ids.Next();
        device.Attach(new NativeSessionAuthority(kind, session), workspaceId);
        foreach (var (source, copy) in copies) Announce(new TabCopied(workspaceId, source, copy));
    }

    /// Opens the session this core keeps in its file, then attaches the sync
    /// component it stages into, so the transport hears the launch stage. A
    /// session already open publishes itself again.
    internal void OpenStored() {
        if (storedSession is not { } session) throw new Rejected(new NoStoredSession());
        if (device.Identity(session) is { } open) {
            Announce(new WorkspaceOpened(open, session.Kind, session.Current));
            return;
        }
        if (session.IsReleased) throw new Rejected(new StoredSessionClosed());
        var workspaceId = ids.Next();
        device.AttachPersistent(session, storedSelection, workspaceId);
        session.AttachSync(storedSync!);
        foreach (var (source, copy) in repairedCopies) Announce(new TabCopied(workspaceId, source, copy));
        // A device that never chose a level blocks at Balanced until its
        // persistent Spaces can say otherwise, so another level they give it
        // is announced, and kept from then on.
        if (device.OpeningChangesContentBlockingLevel()) Announce(new FilterListsChanged(filters.States()));
    }

    /// `session`, a seed, repaired as the file's session is when it loads,
    /// with each tab the repair gave a new identity and the tab it came from.
    /// Throws `Rejected` with `InvalidSession` naming the first rule it breaks
    /// that the repair cannot mend.
    private (SessionState Session, IReadOnlyList<(Guid Source, Guid Copy)> Copies) Seeded(SessionState session) {
        var repaired = NativeSessionMaintenance.RepairSeed(session, clock.Now, ids, out var origins);
        return (repaired, NativeSessionMaintenance.Copies(repaired, origins));
    }

    /// The session a workspace of `kind` starts with when it keeps no file and
    /// has no seed: one Space of its kind's template, or the practice Space
    /// for the practice, stamped as the session stores the time.
    internal SessionState Template(WorkspaceKind kind) {
        var now = StoredSessionCodec.Date(StoredSessionCodec.Seconds(clock.Now));
        var template = kind.IsPractice ? SpaceTemplate.Practice : SpaceTemplate.For(kind.IsPrivate);
        var space = template.Make(ids.Next(), ids.Next(), ids.Next, number: 1, now);
        return new([space], DefaultSpaceId: null, DisposableSeedMarker: null, SpaceDeletions: [], AppPreferences: null);
    }

    /// Closes a workspace and, first, every workspace that borrows from it:
    /// its session takes no edits, its pages go and their engines close what
    /// they hold, then its windows close, keeping their saved records, and its
    /// sync stops once its queued stages ran. The caller holds the lock.
    internal void Close(Guid workspaceId) {
        if (device.Attached(workspaceId) is not { } session) return;
        foreach (var borrower in device.Borrowers(session)) Close(borrower);
        session.Close();
        var dropped = new ChangeFeed();
        pages.Drop(workspaceId, dropped, Issue);
        PublishEngines(dropped.Publish);
        foreach (var change in dropped.Published) Announce(change);
        device.Detach(workspaceId);
        if (ReferenceEquals(session, storedSession)) storedSync?.Stop();
    }

    /// The host has one private frame at a time. A new identity proves that
    /// the previous frame went away, even when its renderer never confirmed close.
    internal void OpenPrivateWindowWorkspace(Guid windowId, ChangeFeed changes) {
        foreach (var previous in privateWindowWorkspaces.Keys.Where(id => id != windowId).ToArray())
            ClosePrivateWindow(previous, changes);
        EraseClosedPrivateProfiles(changes);
        if (privateWindowWorkspaces.TryGetValue(windowId, out var existing) && device.Attached(existing) is { } opened) {
            Announce(new WorkspaceOpened(existing, opened.Kind, opened.Current));
            return;
        }
        var workspaceId = ids.Next();
        var kind = WorkspaceKind.Private;
        device.Attach(new NativeSessionAuthority(kind, Template(kind)), workspaceId);
        privateWindowWorkspaces[windowId] = workspaceId;
    }

    internal void ClosePrivateWindowWorkspace(Guid windowId, ChangeFeed changes) {
        ClosePrivateWindow(windowId, changes);
        EraseClosedPrivateProfiles(changes);
    }

    private void ClosePrivateWindow(Guid windowId, ChangeFeed changes) {
        if (!privateWindowWorkspaces.Remove(windowId, out var workspaceId) || device.Attached(workspaceId) is not { } workspace)
            return;
        var session = workspace.Current;
        var profileIds = session.Spaces.SelectMany(space => new[] { space.ProfileId, space.OwnProfileId })
            .Concat(session.SpaceDeletions.SelectMany(deletion => deletion.Erasing))
            .Concat(pages.All.Where(page => page.WorkspaceId == workspaceId).Select(page => page.ProfileId))
            .Distinct().ToArray();
        closedPrivateProfiles.UnionWith(profileIds);
        Close(workspaceId);
        foreach (var profileId in profileIds) new RemoveProfileDownloads(profileId).Run(this, changes);
    }

    /// A refused erasure stays pending for the next private window operation.
    private void EraseClosedPrivateProfiles(ChangeFeed changes) {
        closedPrivateProfiles.RemoveWhere(dataDeletions.Erased);
        foreach (var profileId in closedPrivateProfiles.Where(id => !dataDeletions.Erasing(id))) {
            var deletion = new DeleteProfileData(ids.Next(), profileId, Ephemeral: true);
            dataDeletions.Handle(deletion, changes, Issue);
        }
    }

    /// Opens a window and its borrowed workspace in one turn. Reloading the
    /// native frame publishes what it already owns, including its current tabs.
    internal void OpenBorrowedWindow(Guid windowId, Guid workspaceId, Guid spaceId, Guid profileId, ChangeFeed changes) {
        var existing = WindowWorkspace(windowId);
        if (existing is not null) {
            if (existing.Kind.OwnsSpaces) throw new Rejected(new WindowNotOpen(windowId));
            Announce(new WorkspaceOpened(existing.WorkspaceId, existing.Kind, existing.Current));
        }
        var borrowed = existing?.WorkspaceId ?? ids.Next();
        if (existing is null) device.Attach(Workspace(workspaceId).BorrowForWindow(spaceId, profileId), borrowed);
        device.Handle(new OpenWindow(windowId, borrowed, Saved: false, CopyingWindowId: null, ShowingSpaceId: spaceId,
            ShowingTabs: [], RestoresTabs: false), DeviceTurn(changes));
        pages.RecoverShown(changes, Issue);
    }

    /// Discards the borrowed workspace and its pages and window in one turn.
    /// The native frame's identity also works before its interface mounts.
    internal void CloseBorrowedWindow(Guid windowId) {
        if (WindowWorkspace(windowId) is { Kind.OwnsSpaces: false } workspace) Close(workspace.WorkspaceId);
    }

    /// Discards the workspace of a transient native frame that has gone away.
    /// The interface may already have closed it or never opened it.
    public IReadOnlyList<Change> TransientFrameRemoved(Guid windowId) => Turn(changes => {
        if (privateWindowWorkspaces.ContainsKey(windowId)) ClosePrivateWindowWorkspace(windowId, changes);
        else CloseBorrowedWindow(windowId);
    });

    private NativeSessionAuthority? WindowWorkspace(Guid windowId) =>
        device.OpenWindow(windowId) is { } window ? device.Attached(window.WorkspaceId) : null;

    /// A borrowed workspace whose owner no longer lends its Space closes. Only
    /// an intent changes an owner's session, so the intent holds the lock here
    /// and delivers what the close issued once it lets go.
    private void CloseBorrower(Guid workspaceId) {
        if (!gate.IsHeldByCurrentThread)
            throw new InvalidOperationException("A borrowed workspace closes only inside the intent that ended its loan.");
        Close(workspaceId);
    }

    /// The workspace `workspaceId` names.
    internal NativeSessionAuthority Workspace(Guid workspaceId) => device.Workspace(workspaceId);

    #endregion
}
