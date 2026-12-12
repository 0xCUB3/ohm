using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The frame that claimed the popup now holds its page in the engine.
public sealed record CompleteOfferedWindow(Guid PageId, Guid ShellWindowId) : PageIntent {
    #region Actions - Pages

    internal override void Apply(Pages pages, PageTurn turn) {
        var page = pages.Known(PageId);
        if (page.WindowHandoff?.Complete(ShellWindowId) == true) page.QuickWindowFrameId = ShellWindowId;
    }

    #endregion
}
