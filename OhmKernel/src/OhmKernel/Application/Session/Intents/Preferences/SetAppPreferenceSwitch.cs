using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Turns one on-or-off choice of the app's behavior preferences on or off,
/// leaving every other as it is. The persistent workspace keeps them on this
/// device; they never sync.
public sealed record SetAppPreferenceSwitch(Guid WorkspaceId, AppPreferenceSwitch Choice, bool IsOn) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        workspace.RequirePreferenceOwner();
        return workspace.Preferred(turn.Basis, Choice.Setting(workspace.Preferences(turn.Basis), IsOn));
    }

    #endregion
}
