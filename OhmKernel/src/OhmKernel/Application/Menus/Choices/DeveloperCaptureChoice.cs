using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Acts on the same hosted page that offered a developer capture action.
public sealed record DeveloperCaptureChoice(DeveloperCaptureAction Action) : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        var run = CommandExecution.Create(turn.App, turn.Context, turn.Changes);
        if (DeveloperCaptureMenu.PageFor(run) is { } page) run.Request(Action.RequestFor(page.Id));
    }

    #endregion
}
