using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The page `PageId` names, which its engine opened by itself (`PageOffered`),
/// came from a link that gives it no `window.opener`, as `target="_blank"`
/// does. Nothing ties it to its opener's engine, so it follows the engine
/// chosen for each site it heads to. A page the core no longer hosts changes
/// nothing.
public sealed record DetachPageFromOpener(Guid PageId) : PageIntent {
    #region Actions - Pages

    internal override void Apply(Pages pages, PageTurn turn) => pages.Hosted(PageId)?.LeaveOpenersEngine();

    #endregion
}
