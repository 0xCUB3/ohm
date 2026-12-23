using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The journal's current record for each of `Records`, as the cloud transport
/// uploads it. Refused as a `CloudSyncIntent` is, with `NoStoredSession` or
/// `StoredSessionClosed`.
public sealed record RecordsToUpload(IReadOnlyList<SyncRecordReference> Records) : Query<UploadBatch> {
    #region Variables

    /// It reads the journal, which keeps a lock of its own.
    internal override bool AnsweredUnderLock => false;

    #endregion

    #region Actions - Answering

    internal override UploadBatch Answer(OhmApp app) => Answer(app.StoredSyncSession(), app.Settings, app.Device.SyncPartsOff);

    /// The journal's current record for each reference `query` names, and the
    /// references it no longer holds, which is every one while this session is
    /// a disposable seed. Throws `Rejected` as `AttachedSync` does.
    private UploadBatch Answer(NativeSessionAuthority workspace, SettingsSync settings, IReadOnlySet<SyncPart> off) {
        var (journal, uploadsNothing) = workspace.SyncedJournal();
        var held = new List<SyncRecord>(Records.Count);
        var gone = new List<SyncRecordReference>();
        foreach (var reference in Records) {
            if (reference.Kind.IsSetting) {
                if (settings.Record(reference) is { } setting) held.Add(setting);
                else gone.Add(reference);
            } else if (uploadsNothing || off.Contains(SyncPart.Of(reference.Kind)) || !journal.Holds(reference)) gone.Add(reference);
            else if (journal.Uploading(reference) is { } record) held.Add(record);
        }
        return new(held, gone);
    }

    #endregion
}
