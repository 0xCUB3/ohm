using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Removes the history entry for one address from a Space, and from every
/// Space of its group, whose history they share. The address is compared the
/// way history records it, without its fragment, so an address history never
/// records removes nothing.
public sealed record RemoveHistoryAddress(Guid WorkspaceId, Guid SpaceId, string Address) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        var address = new WebAddress(Address).Normalized;
        var remaining = workspace.GroupEditable(turn.Basis, SpaceId)
            .Select(space => space.WithoutHistory(entry => address is not null && entry.Url == address));
        return new(turn.Basis.Replacing([.. remaining]), SyncStaging.Deletion);
    }

    #endregion

    #region Actions - Routing

    /// Removes the address, then its website from the privacy report once the
    /// history holds no other address of it.
    internal override void Commit(OhmApp app, ChangeFeed changes) {
        base.Commit(app, changes);
        var workspace = app.Device.Workspace(WorkspaceId);
        var spaces = workspace.GroupEditable(workspace.Current, SpaceId).ToArray();
        if (new WebAddress(Address).Website is { } website
            && !spaces.Any(space => space.History.Any(entry => new WebAddress(entry.Url).Website == website)))
            app.Device.ForgetPrivacyReport([.. spaces.Select(space => space.ProfileId)], website);
    }

    #endregion
}
