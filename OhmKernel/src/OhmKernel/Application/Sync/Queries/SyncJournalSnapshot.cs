using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Every sendable record currently held in the stored session's sync journal,
/// without changing which records wait for iCloud upload. Refused as a
/// `CloudSyncIntent` is, with `NoStoredSession` or `StoredSessionClosed`.
public sealed record SyncJournalSnapshot : Query<SyncJournalSnapshotList> {
    #region Variables

    /// It reads the journal, which keeps a lock of its own.
    internal override bool AnsweredUnderLock => false;

    #endregion

    #region Actions - Answering

    internal override SyncJournalSnapshotList Answer(OhmApp app) {
        var (journal, uploadsNothing) = app.StoredSyncSession().SyncedJournal();
        return new(uploadsNothing ? [] : journal.AllSendableRecords());
    }

    #endregion
}
