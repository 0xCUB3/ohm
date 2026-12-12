using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Chooses where a pinned tab opens after it is closed.
public sealed record ChoosePinnedTabClose(Guid WorkspaceId, SavedTabClosePolicy Policy) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        workspace.RequirePreferenceOwner();
        return workspace.Preferred(turn.Basis, workspace.Preferences(turn.Basis) with { PinnedTabClose = Policy });
    }

    #endregion
}
