using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Closes a tab open on another device, which closes it once it hears, unless
/// the person used it there since. The tab goes to the archive every device
/// shares. Changes nothing for a tab that is not open elsewhere.
public sealed record CloseTabOnOtherDevice(Guid TabId) : CloudSyncIntent {
    #region Actions - Sync

    internal override IncomingSyncRecords? Apply(NativeSessionAuthority workspace, CloudSyncTurn turn) {
        turn.Sync.Flush();
        var records = new IncomingSyncRecords(turn.Sync.Snapshot.Closing(TabId, turn.Now));
        if (!records.IsEmpty) workspace.Converging(turn.Sync, records, replacing: false, turn.Now, turn.Ids, turn.CommitGate, markPending: true);
        return null;
    }

    #endregion
}
