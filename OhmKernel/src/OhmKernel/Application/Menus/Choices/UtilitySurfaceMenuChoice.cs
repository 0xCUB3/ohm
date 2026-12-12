using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A list `Surface` chosen from the menu of a Space's Common Lists button,
/// which the platform makes the list the button opens.
public sealed record UtilitySurfaceMenuChoice(Guid WorkspaceId, Guid SpaceId, UtilitySurface Surface) : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (MenuSpace.Unlocked(turn.App, WorkspaceId, turn.WindowId, SpaceId) is not null) Surface.Choose(SpaceId, turn);
    }

    #endregion
}
