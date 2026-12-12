using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A tab menu's row `Action` chosen for the tab `TabId` of a Space.
public sealed record TabMenuChoice(Guid WorkspaceId, Guid SpaceId, Guid TabId, TabMenuAction Action, bool IsNativeResident = false)
    : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (TabMenuSubject.Of(turn.App, WorkspaceId, turn.WindowId, SpaceId, TabId, turn.Context.LayoutDirection,
                IsNativeResident) is { } subject)
            Action.Run(subject, turn);
    }

    #endregion
}
