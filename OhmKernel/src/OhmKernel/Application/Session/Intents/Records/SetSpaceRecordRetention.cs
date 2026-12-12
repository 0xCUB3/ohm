using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Keeps one `Category` of a Space's records for `Retention`, every other
/// category as the Space keeps it now, as the Mac's
/// `BrowserDataRetentionSettingsSection` applies a choice: the group shares
/// it, as `SetBrowsingPreferences` shares a retention, and the session is
/// swept at once under it, the download records it outlives with it, as the
/// Mac sweeps after the choice. A shorter time deletes older records, so
/// Settings asks before it sends one.
public sealed record SetSpaceRecordRetention(Guid WorkspaceId, Guid SpaceId, DataRetentionCategory Category, DataRetention Retention)
    : SessionIntent(WorkspaceId) {
    #region Actions - Session

    /// Sets the one category on the Space's browsing preferences as they
    /// stand, which `SetBrowsingPreferences` then shares and sweeps.
    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        ArgumentNullException.ThrowIfNull(Category);
        ArgumentNullException.ThrowIfNull(Retention);
        var browsing = workspace.Editable(turn.Basis, SpaceId).Settings.BrowsingPreferences;
        return new SetBrowsingPreferences(WorkspaceId, SpaceId, browsing.CurrentTabCleanup, browsing.ContentBlocking,
            Category.Keeping(browsing.DataRetention, Retention)).Edit(workspace, turn);
    }

    #endregion

    #region Actions - Routing

    /// Keeps the retention, then sweeps the session and the download records
    /// of its profiles, as `SweepExpiredRecords` does.
    internal override void Commit(OhmApp app, ChangeFeed changes) {
        base.Commit(app, changes);
        new SweepExpiredRecords(WorkspaceId).Commit(app, changes);
    }

    #endregion
}
