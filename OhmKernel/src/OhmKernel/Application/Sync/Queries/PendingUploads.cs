using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Which records of the stored session's journal wait to upload. Refused as a
/// `CloudSyncIntent` is, with `NoStoredSession` or `StoredSessionClosed`.
public sealed record PendingUploads : Query<PendingUploadList> {
    #region Variables

    /// It reads the journal, which keeps a lock of its own.
    internal override bool AnsweredUnderLock => false;

    #endregion

    #region Actions - Answering

    internal override PendingUploadList Answer(OhmApp app) {
        var session = app.StoredSyncSession().PendingRecords(app.Device.SyncPartsOff);
        var (uploads, removals) = app.Settings.Pending();
        return new([.. session, .. uploads], removals);
    }

    #endregion
}
