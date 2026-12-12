using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A setup Space menu's row `Action` chosen for the Space `SpaceId` of the
/// manual setup over the workspace `WorkspaceId`.
public sealed record SetupSpaceMenuChoice(Guid WorkspaceId, Guid SpaceId, SetupSpaceMenuAction Action) : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (SetupSpaceMenuAction.Subject(turn.App, WorkspaceId, SpaceId) is { } subject) Action.Run(subject, turn);
    }

    #endregion
}
