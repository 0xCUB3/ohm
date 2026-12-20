using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Merges records received from a paired peer over Device Link (LAN or
/// Tailscale) into the stored session and its journal, marking newly taken or
/// peer-winning records as pending so they also propagate to iCloud when
/// iCloud Sync is enabled on this device.
[MessageLimit(MessageLimitAttribute.SessionBytes)]
public sealed record MergePeerSyncRecords(IReadOnlyList<SyncRecord> Records) : CloudSyncIntent {
    #region Actions - Sync

    internal override IncomingSyncRecords? Apply(NativeSessionAuthority workspace, CloudSyncTurn turn) {
        var records = new IncomingSyncRecords(Records);
        if (!records.IsEmpty) workspace.Converging(turn.Sync, records, replacing: false, turn.Now, turn.Ids, turn.CommitGate, markPending: true);
        return records;
    }

    #endregion
}
