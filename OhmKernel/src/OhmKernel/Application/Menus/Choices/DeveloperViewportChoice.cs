using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Selects a preview on the page that offered the viewport menu.
public sealed record DeveloperViewportChoice(Guid PageId, DeveloperViewportPreset Preset) : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (!turn.App.Device.Platform.SupportsDeveloperToolbar || turn.Context.PageId != PageId) return;
        CommandExecution.Create(turn.App, turn.Context, turn.Changes).Request(new SelectDeveloperViewport(PageId, Preset));
    }

    #endregion
}
