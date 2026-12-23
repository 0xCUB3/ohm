using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// What the stored session's journal offers a linked device: every record
/// that may leave this one, by version. `RecordsToUpload` answers what they
/// hold. A disposable seed offers nothing. Refused as a `CloudSyncIntent` is,
/// with `NoStoredSession` or `StoredSessionClosed`.
public sealed record SyncJournalManifest : Query<SyncManifest> {
    #region Variables

    /// It reads the journal, which keeps a lock of its own.
    internal override bool AnsweredUnderLock => false;

    #endregion

    #region Actions - Answering

    internal override SyncManifest Answer(OhmApp app) {
        var (journal, uploadsNothing) = app.StoredSyncSession().SyncedJournal();
        return uploadsNothing ? new([]) : journal.Manifest();
    }

    #endregion
}
