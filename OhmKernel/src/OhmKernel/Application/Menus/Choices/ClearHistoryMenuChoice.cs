using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The destructive row of the filter menu of the `Surface` list of a Space,
/// which asks the platform to confirm clearing the Space's history.
public sealed record ClearHistoryMenuChoice(Guid WorkspaceId, Guid SpaceId, UtilitySurface Surface) : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (MenuSpace.Unlocked(turn.App, WorkspaceId, turn.WindowId, SpaceId) is { } scope) Surface.ClearHistory(scope, turn);
    }

    #endregion
}
