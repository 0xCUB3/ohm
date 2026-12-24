using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// An extension toolbar menu's row `Action` chosen for the extension
/// `ExtensionId` in the Space `SpaceId`.
public sealed record ExtensionMenuChoice(Guid SpaceId, string ExtensionId, ExtensionMenuAction Action)
    : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (ExtensionMenuSubject.Of(turn.App, turn.WindowId, SpaceId, ExtensionId) is { } subject)
            Action.Run(subject, turn);
    }

    #endregion
}
