using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Chooses what a new window shows first.
public sealed record ChooseStartupBehavior(Guid WorkspaceId, StartupBehavior Behavior) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        workspace.RequirePreferenceOwner();
        return workspace.Preferred(turn.Basis, workspace.Preferences(turn.Basis) with { Startup = Behavior });
    }

    #endregion
}
