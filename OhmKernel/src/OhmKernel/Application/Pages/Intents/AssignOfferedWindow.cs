using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The frame showing an adopted page claims it before moving it in the engine.
public sealed record AssignOfferedWindow(Guid PageId, Guid ShellWindowId) : PageIntent {
    #region Actions - Pages

    internal override void Apply(Pages pages, PageTurn turn) =>
        pages.Known(PageId).WindowHandoff?.Assign(ShellWindowId, turn.Changes);

    #endregion
}
