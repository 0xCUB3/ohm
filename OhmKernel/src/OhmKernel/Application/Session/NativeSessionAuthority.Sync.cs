using System.Text.Json;
using System.Text.Json.Nodes;

using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

#region Types

/// What one intent of the cloud transport needs: the sync component the
/// session stages into, the time it runs at, where the identities repair gives
/// come from, the lock the host's intents take, which a merge or
/// replacement commits holding, taken before its journal transaction, the
/// settings that sync beside the session, and the parts kept off this device.
internal sealed record CloudSyncTurn(NativeSyncAuthority Sync, DateTimeOffset Now, IIdSource Ids, Lock CommitGate, SettingsSync Settings,
    IReadOnlySet<SyncPart> Off) {
    #region Actions - Parts

    /// The session's records among `records`, which came `from` there, once
    /// the settings took theirs.
    public IReadOnlyList<SyncRecord> Session(IReadOnlyList<SyncRecord> records, SettingsSource from) => Settings.Take(records, from);

    /// Those with this device's own of each part it keeps to itself, so
    /// replacing the rest leaves it as it is.
    public IReadOnlyList<SyncRecord> Whole(IReadOnlyList<SyncRecord> records) {
        Sync.Flush();
        return [.. Session(records, SettingsSource.WholeCloud), .. Sync.Snapshot.UploadingKinds(kind => Off.Contains(SyncPart.Of(kind)))];
    }

    #endregion
}

#endregion

public sealed partial class NativeSessionAuthority {
    #region Static Variables

    /// How often a merge computed outside the lock is computed again when the
    /// session moved meanwhile, before it computes holding the lock.
    private const int ConvergenceAttempts = 3;

    #endregion

    #region Types

    /// What converging with the cloud's records makes: the journal, the session
    /// and the tabs repair gave a new identity, each with the tab whose image
    /// it wears.
    private sealed record Convergence(NativeSyncJournal Journal, SessionState Session, SessionTabEvents Events);

    #endregion

    #region Variables

    /// The last state seen to hold no tab another device closed.
    private SessionState? settled;

    /// Whether this session is the disposable seed a first launch made, which
    /// never syncs.
    internal bool IsDisposableSeed {
        get {
            lock (Gate) return session.DisposableSeedMarker is not null;
        }
    }

    #endregion

    #region Actions - Cloud sync

    /// Runs one intent from the cloud transport at `now`, drawing the
    /// identities repair gives from `ids`, and saves what it changed before it
    /// returns; see `CloudSyncIntent`. It runs on the transport's thread,
    /// holding no lock. A merge or replacement commits holding `commitGate`,
    /// the lock the host's intents take, so what it publishes joins their
    /// order whole; an intent about the journal alone never takes it. Answers
    /// the intent's receipts: `SyncRecordsSkipped` when it left records out.
    /// Throws `Rejected`.
    internal IReadOnlyList<Change> Handle(CloudSyncIntent intent, DateTimeOffset now, IIdSource ids, Lock commitGate, SettingsSync settings,
        IReadOnlySet<SyncPart> off) {
        ArgumentNullException.ThrowIfNull(intent);
        ArgumentNullException.ThrowIfNull(ids);
        var records = intent.Apply(this, new CloudSyncTurn(AttachedSync(), now, ids, commitGate, settings, off));
        return records?.Receipt ?? [];
    }

    /// The sync component this session stages into. Throws `Rejected` with
    /// `StoredSessionClosed` once the session closed, and `NoStoredSession`
    /// before a sync is attached.
    private NativeSyncAuthority AttachedSync() {
        lock (Gate) {
            if (released) throw new Rejected(new StoredSessionClosed());
            return sync ?? throw new Rejected(new NoStoredSession());
        }
    }

    /// Merges `records` into the session and its journal, or replaces both
    /// with them. The result is computed holding no lock and no journal
    /// transaction, from the session and the journal as they were once no
    /// transaction was in progress, and committed holding `commitGate`, then
    /// a transaction, then the gate, when neither moved and no stage was
    /// queued meanwhile; otherwise it is computed again, a few times, then
    /// holding all three. An intent saved with its journal holds `commitGate`
    /// while it waits for a transaction, so a merge never waits for
    /// `commitGate` holding one. The commit reserves, saves the session and
    /// its journal, and publishes both before `commitGate` is released. The
    /// stages still queued are superseded before each computation, and a
    /// merge deletes each record their edits removed for the reason of the
    /// edit that removed it; a merge that never commits queues them again.
    internal void Converging(NativeSyncAuthority sync, IncomingSyncRecords records, bool replacing, DateTimeOffset now,
        IIdSource ids, Lock commitGate, bool seedOnly = false, bool markPending = false) {
        // The stages this merge superseded, until the transaction that commits it takes them over.
        var superseded = sync.Supersede();
        NativeSessionReplacement? reserved = null;
        try {
            for (int attempt = 0; ; attempt++) {
                Convergence? computed = null;
                NativeSyncJournal? journal = null;
                ulong revision = 0;
                if (attempt < ConvergenceAttempts) {
                    SessionState basis;
                    SyncRemovals pendingRemovals;
                    lock (Gate) {
                        journal = sync.Settled();
                        var (replaced, _, removals) = sync.SupersedeWithRemovals();
                        superseded = SyncStager.Request.Covering(superseded, replaced);
                        pendingRemovals = removals;
                        (basis, revision) = (IntentBasis(), Revision);
                    }
                    if (seedOnly && basis.DisposableSeedMarker is null) {
                        sync.Requeue(superseded);
                        return;
                    }
                    computed = Converge(journal, pendingRemovals, basis, records, replacing, now, ids, markPending);
                }
                sync.RequireNoTransactionHeldHere();
                lock (commitGate) {
                    var transaction = sync.BeginTransaction();
                    transaction.Superseded = superseded;
                    superseded = null;
                    try {
                        lock (Gate) {
                            var covered = transaction.Superseded?.Sequence;
                            var pendingRemovals = Supersede(sync, transaction);
                            if (computed is null) {
                                var basis = IntentBasis();
                                if (seedOnly && basis.DisposableSeedMarker is null) {
                                    transaction.Dispose();
                                    return;
                                }
                                computed = Converge(transaction.Journal, pendingRemovals, basis, records, replacing, now, ids, markPending);
                            } else if (Revision != revision || !ReferenceEquals(transaction.Journal, journal)
                                || transaction.Superseded?.Sequence != covered) {
                                superseded = transaction.Abandon();
                                continue;
                            }
                            reserved = Reserving(transaction, computed);
                        }
                    } catch {
                        transaction.Dispose();
                        throw;
                    }
                    Committing(sync, transaction, reserved);
                    return;
                }
            }
        } catch (Exception error) when (reserved is null) {
            sync.Requeue(superseded);
            throw Refusal(error);
        }
    }

    /// Saves `reserved` with the journal `transaction` holds, then publishes
    /// both. A failed save leaves the session, the journal and the file as they
    /// were. The caller holds the lock the host's intents take.
    private void Committing(NativeSyncAuthority sync, NativeSyncTransaction transaction, NativeSessionReplacement reserved) {
        try {
            reserved.BindSync(transaction);
            SaveAndCommit(reserved);
        } catch (Exception error) {
            reserved.Dispose();
            transaction.Dispose();
            throw Refusal(error);
        }
        sync.AnnounceStaged();
    }

    /// Makes `transaction` cover the stages queued since it last superseded
    /// them and records the highest queued version and uncommitted removals
    /// it now covers. The caller holds the gate.
    private static SyncRemovals Supersede(NativeSyncAuthority sync, NativeSyncTransaction transaction) {
        var (replaced, version, removals) = sync.SupersedeWithRemovals();
        transaction.Superseded = SyncStager.Request.Covering(transaction.Superseded, replaced);
        transaction.CoversVersion = version;
        return removals;
    }

    /// The journal and session `records` make of `basis` and `journal`, once
    /// the edits in `pendingRemovals` are deleted for their reasons, at `now`,
    /// with the tabs repair gave a new identity.
    private Convergence Converge(NativeSyncJournal journal, SyncRemovals pendingRemovals, SessionState basis,
        IncomingSyncRecords records, bool replacing, DateTimeOffset now, IIdSource ids, bool markPending = false) {
        if (!replacing) records.RequireSameSpaces(journal);
        var emptySpace = SpaceTemplate.Ordinary.Make(Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid, number: 1, now);
        var result = NativeSyncSessionTransition.Prepare(journal, basis, records.Batch(), replacing, now, emptySpace, Access, ids,
            Device?.OnScreen(WorkspaceId, basis) ?? new HashSet<Guid>(), pendingRemovals.Reasons(SyncDeletionReason.Superseded), pendingRemovals.Emptied, markPending: markPending);
        _ = result.Journal.Read();
        return new(result.Journal, result.Session, new(Copies(basis, result.Session, result.Origins), Favicon: null));
    }

    /// Closes each tab another device closed that no window shows any more, as
    /// a merge does with one no window showed. Called with no lock held.
    internal void LeaveClosedTabs() {
        SessionState previous, next;
        lock (Gate) {
            if (ReferenceEquals(session, settled) || !TakesEdits()) return;
            var closed = session.Spaces.SelectMany(space => space.ClosedElsewhere).ToHashSet();
            if (closed.Count == 0) {
                settled = session;
                return;
            }
            closed.ExceptWith(device?.OnScreen(workspaceId, session) ?? new HashSet<Guid>());
            if (closed.Count == 0) return;
            var now = Stamp(sync?.Clock.Now ?? DateTimeOffset.UtcNow);
            next = session with { Spaces = [.. session.Spaces.Select(space => space.Closing(closed, now))] };
            previous = Accept(next);
        }
        Published(previous, next, followUp: null, SessionTabEvents.None);
    }

    /// The tabs repair gave a new identity that the session held before, each
    /// with the tab it was.
    private static IReadOnlyList<SessionTabCopy> Copies(SessionState basis, SessionState next, IReadOnlyList<NativeSessionMaintenance.TabOrigin> origins) {
        var held = basis.Spaces.SelectMany(space => space.Tabs.Select(tab => (space.Id, tab.Id))).ToHashSet();
        var copies = new List<SessionTabCopy>();
        foreach (var origin in origins) {
            var space = next.Spaces[origin.SpaceIndex];
            var copy = space.Tabs[origin.TabIndex].Id;
            var source = (origin.SourceSpaceId, origin.SourceTabId);
            if (copy != source.Item2 && held.Contains(source)) copies.Add(new(source.Item2, copy));
        }
        return copies;
    }

    /// Reserves `computed` while it is saved with its journal, which
    /// `transaction` takes. The caller holds the gate, and binds the two.
    private NativeSessionReplacement Reserving(NativeSyncTransaction transaction, Convergence computed) {
        Validate(computed.Session);
        ValidateBorrowedSession(computed.Session);
        transaction.Adopt(computed.Journal);
        _ = transaction.Seal();
        return Reserve(computed.Session, completes: null, followUp: null, computed.Events);
    }

    /// Rebases the journal above `records`, the cloud's, from the session as
    /// it is, so every record waits to upload, and saves the journal. The
    /// session does not change. The stages still queued are superseded first,
    /// and each record their edits removed is deleted for the reason of the
    /// edit that removed it; a transaction that never commits queues them
    /// again.
    internal void Overwriting(NativeSyncAuthority sync, IncomingSyncRecords records, DateTimeOffset now) {
        var superseded = sync.Supersede();
        var transaction = sync.BeginTransaction();
        transaction.Superseded = superseded;
        try {
            SessionState basis;
            SyncRemovals pendingRemovals;
            lock (Gate) {
                pendingRemovals = Supersede(sync, transaction);
                basis = IntentBasis();
            }
            var removals = pendingRemovals.Reasons(SyncDeletionReason.Superseded);
            transaction.Adopt(transaction.Journal.Overwrite(StoredSessionCodec.Encode(basis), records.Batch(),
                StoredSessionCodec.Seconds(now), removals));
            _ = transaction.Seal();
            transaction.CommitDurably();
        } catch (Exception error) {
            transaction.Dispose();
            throw Refusal(error);
        }
    }

    /// Takes the cloud's word that it saved `uploaded`, and saves the journal
    /// before it returns. The session does not change.
    internal static void Acknowledging(NativeSyncAuthority sync, IReadOnlyList<UploadedRecord> uploaded) {
        ArgumentNullException.ThrowIfNull(uploaded);
        var transaction = sync.BeginTransaction();
        try {
            transaction.Acknowledge(uploaded);
            _ = transaction.Seal();
            transaction.CommitDurably();
        } catch (Exception error) {
            transaction.Dispose();
            throw Refusal(error);
        }
    }

    /// Has this device's tabs carry its `name` and `symbol`, saved before it returns.
    internal static void Naming(NativeSyncAuthority sync, string name, string symbol) {
        if (ReferenceEquals(sync.Snapshot.Named(name, symbol), sync.Snapshot)) return;
        var transaction = sync.BeginTransaction();
        try {
            transaction.Name(name, symbol);
            _ = transaction.Seal();
            transaction.CommitDurably();
        } catch (Exception error) {
            transaction.Dispose();
            throw Refusal(error);
        }
    }

    /// The rejection `error`, a failure to take the cloud's records, stands
    /// for. A save that failed is `SaveFailed`; a rule that names a flaw of
    /// the records is `InvalidSyncRecords` with that flaw; a rule that names
    /// only how a stage fails, such as a journal that cannot record the
    /// result, is `SyncStagingRefused`; and a failure no rule names is
    /// `InvalidSyncRecords` with `Unexpected`, never a fault the host sees.
    private static Rejected Refusal(Exception error) => error switch {
#if OHM_CROSS_CHECKS
        // A cross-check that disagreed is a fault in the core that tests must see.
        System.Diagnostics.UnreachableException => throw error,
#endif
        Rejected { Rejection: InvalidSession { Flaw: SessionFlaw.SharedProfile } } =>
            new(new InvalidSyncRecords(SyncRecordFlaw.SharedProfile, null)),
        Rejected { Rejection: InvalidSession } => new(new InvalidSyncRecords(SyncRecordFlaw.Unexpected, null)),
        Rejected rejected => rejected,
        StorageException storage => new(new SaveFailed(storage.Reason)),
        SyncRecordsFlawedException flawed => new(new InvalidSyncRecords(flawed.Flaw, flawed.Subject)),
        BrowserRuleException { Rule.RecordFlaw: { } flaw } => new(new InvalidSyncRecords(flaw, null)),
        BrowserRuleException { Rule.StagingFailure: { } failure } => new(new SyncStagingRefused(failure)),
        JsonException or KeyNotFoundException or FormatException => new(new InvalidSyncRecords(SyncRecordFlaw.MalformedRecord, null)),
        _ => new(new InvalidSyncRecords(SyncRecordFlaw.Unexpected, null))
    };

    #endregion

    #region Actions - Uploads

    /// The records of this session's journal that wait to upload, without
    /// those of a part in `off`; none while it is a disposable seed. Throws
    /// `Rejected` as `AttachedSync` does.
    internal IReadOnlyList<SyncRecordReference> PendingRecords(IReadOnlySet<SyncPart> off) {
        var (journal, uploadsNothing) = SyncedJournal();
        return uploadsNothing ? [] : [.. journal.PendingReferences().Where(record => !off.Contains(SyncPart.Of(record.Kind)))];
    }

    /// The journal this session's sync accepted last, and whether this session
    /// is a disposable seed, which uploads nothing. Throws `Rejected` as
    /// `AttachedSync` does.
    internal (NativeSyncJournal Journal, bool UploadsNothing) SyncedJournal() {
        lock (Gate) return (AttachedSync().Snapshot, session.DisposableSeedMarker is not null);
    }

    #endregion
}
