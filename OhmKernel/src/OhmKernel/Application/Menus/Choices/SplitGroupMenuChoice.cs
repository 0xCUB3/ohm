using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A split menu's row `Action` chosen for the split `GroupId` of a Space.
public sealed record SplitGroupMenuChoice(Guid WorkspaceId, Guid SpaceId, Guid GroupId, SplitGroupMenuAction Action) : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (SplitGroupMenuSubject.Of(turn.App, WorkspaceId, turn.WindowId, SpaceId, GroupId) is { } subject)
            Action.Run(subject, turn);
    }

    #endregion
}
