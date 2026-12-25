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
        var filtered = turn.Session(Records, SettingsSource.Peer).Where(journal.TakesFromPeer).ToArray();
        var records = new IncomingSyncRecords(filtered);
        if (records.IsEmpty) return records;
        bool replaceSeed = workspace.Current.DisposableSeedMarker is not null
            && filtered.Any(record => record.Kind == SyncRecordKind.Space && !record.IsTombstone);
        workspace.Converging(
            turn.Sync, records, replacing: replaceSeed, turn.Now, turn.Ids, turn.CommitGate,
            seedOnly: replaceSeed, markPending: !replaceSeed);
        return records;
    }

    #endregion
}
