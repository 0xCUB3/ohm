using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Applies `LookEdit` to a Space's branding and publishes the updated settings
/// and paint, within the ranges every device draws.
public sealed record EditSpaceLook(Guid WorkspaceId, Guid SpaceId, SpaceLookEdit LookEdit) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        workspace.RequireOwnedSpaces();
        return workspace.SettingSpace(turn.Basis, workspace.Editable(turn.Basis, SpaceId),
            settings => settings with { Branding = LookEdit.Apply(settings.Look) }, SyncStaging.Edit);
    }

    #endregion
}
