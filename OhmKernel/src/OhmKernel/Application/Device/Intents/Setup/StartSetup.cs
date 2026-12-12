using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Opens setup over the workspace for a person arriving by `Entry`, on the
/// entry's first step, in place of any setup open before, and begins or
/// resumes its manual setup. A manual setup kept from before is kept only
/// where the platform keeps one and the entry does not start it over.
///
/// Refused with `PersistentWorkspaceRequired` for a workspace setup cannot
/// change.
public sealed record StartSetup(Guid WorkspaceId, SetupEntry Entry) : SetupFlowIntent {
    #region Actions - Device

    /// Opens setup for `Entry` over its workspace and begins or resumes its
    /// manual setup. A manual setup the device holds is kept only where the
    /// platform keeps one and the entry does not start it over.
    internal override void Apply(Device device, DeviceTurn turn) {
        var authority = device.Workspace(WorkspaceId);
        if (!authority.Kind.KeepsAppPreferences) throw new Rejected(new PersistentWorkspaceRequired(WorkspaceId));
        var session = authority.Current;
        lock (device.Gate) {
            if (Entry.StartsManualSetupOver || !device.Platform.KeepsSetupDraft) device.KeepSetup(null, turn.Changes);
            device.BeginSetup(WorkspaceId, session, startsOver: false, SetupLook.Heraldic, turn.Changes, turn.Ids);
            device.Publish(device.Opening(WorkspaceId, Entry), turn.Changes);
        }
    }

    #endregion
}
