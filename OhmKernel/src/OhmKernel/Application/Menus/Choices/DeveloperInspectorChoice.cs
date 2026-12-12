using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Runs an inspector action on the page that offered it.
public sealed record DeveloperInspectorChoice(SiteControlAction Action) : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) =>
        CommandExecution.Create(turn.App, turn.Context, turn.Changes).Perform(Action);

    #endregion
}
