using System.Text.Json.Nodes;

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
        if (replaceSeed && workspace.Current.DisposableSeedMarker is null)
            MarkPending(turn, filtered);
        return records;
    }

    private static void MarkPending(CloudSyncTurn turn, IReadOnlyList<SyncRecord> incoming) {
        var versions = new Dictionary<string, SyncVersion>(StringComparer.Ordinal);
        foreach (var record in incoming) {
            var name = record.Kind.RecordName(record.Id);
            if (!versions.TryGetValue(name, out var existing) || record.Version.CompareTo(existing) > 0)
                versions[name] = record.Version;
        }
        lock (turn.CommitGate) {
            using var transaction = turn.Sync.BeginTransaction();
            var json = JsonNode.Parse(transaction.Journal.Read())!.AsObject();
            var storedRecords = json[NativeSyncJournal.Key.Records]!.AsArray();
            var pending = json[NativeSyncJournal.Key.PendingRecordIds]!.AsArray();
            var pendingNames = pending.Select(node => SyncJournalRecord.NameOf(node!)).ToHashSet(StringComparer.Ordinal);
            bool changed = false;
            foreach (var node in storedRecords) {
                if (node is not JsonObject obj) continue;
                var record = new SyncJournalRecord(obj);
                if (!versions.TryGetValue(record.Name, out var version) || record.Version != version) continue;
                if (!pendingNames.Add(record.Name)) continue;
                pending.Add(obj[SyncJournalRecord.Key.Id]!.DeepClone());
                changed = true;
            }
            if (!changed) return;
            transaction.Adopt(new NativeSyncJournal(json));
            if (!transaction.Seal()) return;
            transaction.CommitDurably();
        }
    }

    #endregion
}
