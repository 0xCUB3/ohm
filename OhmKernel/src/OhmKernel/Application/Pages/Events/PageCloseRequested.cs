using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A page's own script asked to close its window, as `window.close()` does,
/// once its document agreed to go. The engine keeps the page, and the core
/// decides the same way whichever engine asked: a page another page or an
/// extension opened closes what owns it, as the person closing it would, and
/// so does a tab that has shown nothing, whose address was a download or
/// another app's. Any other page stays. A tab the person saved, or one with a
/// document, is never a site's to close, even when its history holds one page.
public sealed record PageCloseRequested(Guid PageId) : PageEvent(PageId) {
    #region Actions - Pages

    /// A live page another page opened, or a tab with nothing in it, closes its
    /// owner; any other request changes nothing.
    internal override void Apply(Pages pages, Page page, PageTurn turn) {
        bool isEmptyTab = page.DocumentAddress is null && pages.Tab(page) is { Placement.IsDurable: false };
        if (page.Phase != PagePhase.Live || !(page.OpenedByPage || isEmptyTab)) return;
        pages.Watch(page, turn.Changes, watch => watch.Close(page, byItself: true, pages.Clock.Now));
        pages.CloseOwner(page, turn);
    }

    #endregion
}
