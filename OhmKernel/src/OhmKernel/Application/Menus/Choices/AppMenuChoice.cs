using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A menu bar row `Action` of the application's own, chosen in the window
/// and page the choice names.
public sealed record AppMenuChoice(AppMenuAction Action) : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) => Action.Run(new MenuBarSubject(turn.App, turn.Context), turn);

    #endregion
}
