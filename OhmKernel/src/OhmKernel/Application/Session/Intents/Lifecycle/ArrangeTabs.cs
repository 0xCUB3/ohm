using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Puts a Space's open tabs in order: the ones in no folder among themselves,
/// and each folder's among its own. Folders keep their places, a split keeps
/// its cards together, and saved and pinned tabs stay where the person put
/// them.
public sealed record ArrangeTabs(Guid WorkspaceId, Guid SpaceId, TabArrangement Arrangement) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) =>
        workspace.Organizing(turn.Basis, SpaceId, SyncStaging.Edit, edited => edited.ArrangeOpenTabs(Arrangement, turn.Now));

    #endregion
}
