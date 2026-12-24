using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Merges records a linked device sent into the stored session and its
/// journal, as `MergeSyncRecords` does, and has what it took wait to upload,
/// so the person's other devices hear of it through iCloud too. A record that
/// would change what a Space locked here holds is left out.
[MessageLimit(MessageLimitAttribute.SessionBytes)]
public sealed record MergePeerSyncRecords(IReadOnlyList<SyncRecord> Records) : CloudSyncIntent {
    #region Actions - Sync

    internal override IncomingSyncRecords? Apply(NativeSessionAuthority workspace, CloudSyncTurn turn) {
        turn.Sync.Flush();
        var journal = turn.Sync.Snapshot;
        var records = new IncomingSyncRecords([.. turn.Session(Records, SettingsSource.Peer).Where(journal.TakesFromPeer)]);
        if (!records.IsEmpty) workspace.Converging(turn.Sync, records, replacing: false, turn.Now, turn.Ids, turn.CommitGate, markPending: true);
        return records;
    }

    #endregion
}
