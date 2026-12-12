using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// An intent about the browsing data one workspace's session holds: its
/// Spaces' history, archive, tabs, folders and splits. The core stamps the
/// edit with its own clock, and the session publishes what the edit changed.
/// An intent that changes nothing publishes nothing.
public abstract record SessionIntent(Guid WorkspaceId) : Intent {
    #region Variables

    /// Whether the session the edit leaves is checked whole rather than
    /// against the one it edits, as an import that brings Spaces whole is.
    internal virtual bool ValidatesWholeSession => false;

    /// What a menu asks of its window once a dismissal actually commits.
    internal PlatformAction? AfterDismissal { get; init; }

    #endregion

    #region Abstract Methods

    /// The edit the intent makes to the session the turn reads, or null for
    /// one that has nothing to do, such as a sweep the last one covers. The
    /// workspace holds its gate, and validates the edit before it commits it.
    internal abstract SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn);

    #endregion

    #region Actions - Session

    /// Moves what the intent names out of this workspace into another, when
    /// it does, and answers whether it did; without `commits` it only checks
    /// the move. Only a tab moving to a window of another workspace does.
    internal virtual bool MovedAcross(NativeSessionAuthority workspace, DateTimeOffset now, bool commits) => false;

    #endregion

    #region Actions - Routing

    internal sealed override IReadOnlyList<Change> Route(OhmApp app) => app.Turn(changes => Commit(app, changes));

    /// Commits the intent to the session of the workspace it names. An intent
    /// that asks more of the device first or afterwards adds to it.
    internal virtual void Commit(OhmApp app, ChangeFeed changes) => CommitToWorkspace(app);

    /// Commits a tab dismissal after the pages agree where the core owns
    /// that check, and after the native authorizer elsewhere.
    internal void CommitDismissing(OhmApp app, ChangeFeed changes, Guid windowId,
        Func<NativeSessionAuthority, IEnumerable<Guid>> targets, PlatformAction? afterDismissal = null) {
        if (!app.Device.Platform.Tabs.PreparesTabDismissal) {
            CommitToWorkspace(app);
            if (AfterDismissal is { } action) changes.Publish(new PlatformActionRequested(windowId, action));
            return;
        }
        app.ClosePreparations.DismissTabs(app, this, windowId, targets, changes, (answer, tabs) => {
            CommitToWorkspace(app);
            app.Pages.ReleaseDismissedTabs(WorkspaceId, tabs, new PageTurn(answer, app.Issue, app.ClosePreparations));
            if ((afterDismissal ?? AfterDismissal) is { } action) answer.Publish(new PlatformActionRequested(windowId, action));
        });
    }

    private void CommitToWorkspace(OhmApp app) =>
        app.Device.Workspace(WorkspaceId).Handle(this, app.Clock.Now, app.Ids, app.Pages);

    #endregion
}
