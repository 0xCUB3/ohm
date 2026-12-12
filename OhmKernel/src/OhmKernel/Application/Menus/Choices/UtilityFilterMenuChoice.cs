using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A filter `Filter` chosen from the filter menu of the `Surface` list of a
/// Space, which the platform applies to the list it shows.
public sealed record UtilityFilterMenuChoice(Guid WorkspaceId, Guid SpaceId, UtilitySurface Surface, UtilityFilter Filter)
    : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (MenuSpace.Unlocked(turn.App, WorkspaceId, turn.WindowId, SpaceId) is not null) Filter.Run(Surface, turn);
    }

    #endregion
}
