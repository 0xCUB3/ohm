using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Creates the engine view again for a page whose creation failed, and
/// resumes the address it was opening once the new view is ready.
public sealed record RetryPageCreation(Guid PageId) : PageIntent {
    #region Actions - Pages

    internal override void Apply(Pages pages, PageTurn turn) {
        var page = pages.Known(PageId);
        if (page.Phase != PagePhase.Failed) return;
        var workspace = pages.Device.Workspace(page.WorkspaceId);
        _ = pages.Browsing(page);
        var address = page.Live.PendingUrl ?? page.Live.Url ?? pages.Tab(page)?.Url;
        pages.Update(page, turn.Changes, () => page.RetryCreation(address));
        turn.Issue(page.Engine, new CreatePage(page.Id, page.ProfileId, workspace.IsPrivateBrowsing,
            page.NativeWindowId, RestoreState: null));
    }

    #endregion
}
