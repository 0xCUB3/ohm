using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Removes every address a Space's history holds that was visited within
/// `Range`, ending now, and the same from every Space of its group, whose
/// history they share; an address visited earlier too goes with its earlier
/// visits. Without a Space it clears every Space this process may read,
/// passing over one that is locked or being deleted.
public sealed record ClearHistory(Guid WorkspaceId, Guid? SpaceId, BrowsingDataRange Range) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        IEnumerable<SpaceState> spaces = SpaceId is { } spaceId
            ? workspace.GroupEditable(turn.Basis, spaceId) : workspace.EditableSpaces(turn.Basis);
        var since = Range.Since(turn.Now);
        var cleared = spaces.Select(space => space.WithoutHistory(entry => since is null || entry.LastVisitedAt >= since));
        return new(turn.Basis.Replacing([.. cleared]), SyncStaging.Deletion);
    }

    #endregion

    #region Actions - Routing

    /// Clears the history, then what the privacy report says of those Spaces'
    /// websites since, which would tell of the same visits.
    internal override void Commit(OhmApp app, ChangeFeed changes) {
        base.Commit(app, changes);
        var workspace = app.Device.Workspace(WorkspaceId);
        var spaces = SpaceId is { } spaceId ? workspace.GroupEditable(workspace.Current, spaceId) : workspace.EditableSpaces(workspace.Current);
        app.Device.ForgetPrivacyReport([.. spaces.Select(space => space.ProfileId)], Range.Since(app.Clock.Now));
    }

    #endregion
}
