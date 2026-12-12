using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A folder menu's row `Action` chosen for the folder `FolderId` of a Space.
public sealed record FolderMenuChoice(Guid WorkspaceId, Guid SpaceId, Guid FolderId, FolderMenuAction Action) : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (FolderMenuSubject.Of(turn.App, WorkspaceId, turn.WindowId, SpaceId, FolderId) is { } subject) Action.Run(subject, turn);
    }

    #endregion
}
