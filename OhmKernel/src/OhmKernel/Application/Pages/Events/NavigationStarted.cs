using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A page began navigating to `Url`: a load that will replace its document,
/// or, when `SameDocument`, a move within the document it shows, such as
/// `history.pushState` or a fragment. Nothing is recorded until the
/// navigation finishes.
public sealed record NavigationStarted(Guid PageId, string Url, bool SameDocument) : PageEvent(PageId) {
    #region Actions - Pages

    /// A navigation to another document of a site chosen for another engine
    /// may move the page there.
    internal override void Apply(Pages pages, Page page, PageTurn turn) {
        if (SameDocument) return;
        page.Start(Url);
        pages.Head(page, Url, redirected: false, turn);
    }

    #endregion
}
