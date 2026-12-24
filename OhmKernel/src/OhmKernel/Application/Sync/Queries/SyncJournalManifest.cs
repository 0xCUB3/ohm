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
        var off = app.Device.SyncPartsOff;
        return new([.. (uploadsNothing ? [] : journal.Manifest()).Where(entry => !off.Contains(SyncPart.Of(entry.Record.Kind))),
            .. app.Settings.Manifest()], [.. SyncRecordKind.All.Where(kind => !off.Contains(SyncPart.Of(kind)))]);
    }

    #endregion
}
