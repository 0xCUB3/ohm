using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Releases the transient page still owned by this frame. A lost reply
/// during promotion may leave the page already owned by the browser tab.
/// When archiving, a refusal leaves the page with its frame.
public sealed record ReleaseQuickWindowPage(Guid PageId, Guid ShellWindowId, bool Archives = false) : PageIntent {
    #region Actions - Pages

    internal override void Apply(Pages pages, PageTurn turn) {
        if (pages.Hosted(PageId) is not { TabId: null } page) return;
        var owner = page.QuickWindowFrameId ?? page.WindowHandoff?.Notice.ShellWindowId;
        if (owner != ShellWindowId) return;
        if (Archives) {
            var workspace = pages.Device.Workspace(page.WorkspaceId);
            try {
                workspace.Handle(new ArchiveTransientPage(page.WorkspaceId, page.Id, page.SpaceId), pages.Clock.Now, pages.Ids, pages);
            } catch (Rejected error) when (error.Rejection is TransientAlreadyCompleted) {
                // The page already has a saved copy.
            }
        }
        new ReleasePage(PageId, KeepsState: false).Apply(pages, turn);
    }

    #endregion
}
