using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// An extension toolbar menu's row `Action` chosen for the extension
/// `ExtensionId` of the engine `Engine` in the Space `SpaceId`.
public sealed record ExtensionMenuChoice(Guid SpaceId, EngineKind Engine, string ExtensionId, ExtensionMenuAction Action)
    : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (ExtensionMenuSubject.Of(turn.App, turn.WindowId, SpaceId, Engine, ExtensionId) is { } subject)
            Action.Run(subject, turn);
    }

    #endregion
}
