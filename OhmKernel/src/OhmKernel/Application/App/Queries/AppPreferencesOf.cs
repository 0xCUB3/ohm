using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The app-wide behavior preferences the workspace `WorkspaceId` follows:
/// its own, or, for a workspace that keeps none, as the private window's
/// does, the persistent session's. A window whose read model holds only its
/// own workspace asks before it reads one there, as the private window does
/// for Ask before quitting. Refused with `UnknownWorkspace` for a workspace
/// the device has not opened.
public sealed record AppPreferencesOf(Guid WorkspaceId) : Query<AppPreferences> {
    #region Actions - Answering

    internal override AppPreferences Answer(OhmApp app) {
        var workspace = app.Device.Workspace(WorkspaceId);
        return workspace.Preferences(workspace.Current);
    }

    #endregion
}
