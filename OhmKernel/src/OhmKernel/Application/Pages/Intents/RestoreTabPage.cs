using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Creates a page for an unloaded tab and loads its address when the engine
/// has no saved state to restore. A page the tab already owns or is taking
/// satisfies the request and keeps its navigation.
public sealed record RestoreTabPage(Guid PageId, Guid WorkspaceId, Guid SpaceId, Guid TabId, Guid WindowId) : PageIntent {
    #region Actions - Pages

    internal override void Apply(Pages pages, PageTurn turn) {
        if (pages.PageForTab(WorkspaceId, WindowId, TabId) is not null || pages.AwaitsPromotedPage(WorkspaceId, WindowId, TabId))
            return;
        new OpenPage(PageId, WorkspaceId, SpaceId, TabId, WindowId).Apply(pages, turn);
        if (pages.Known(PageId).Live.PendingUrl is not null) return;
        var space = pages.Hosting(pages.Device.Workspace(WorkspaceId), SpaceId);
        var tab = space.Tabs.FirstOrDefault(tab => tab.Id == TabId);
        var address = tab?.Url ?? tab?.SavedUrl;
        if (string.IsNullOrWhiteSpace(address)) return;
        try {
            new LoadAddress(PageId, address).Apply(pages, turn);
        } catch (Rejected refused) when (refused.Rejection is UnsupportedAddress) {
            // A stored address the engine cannot load leaves the newly opened page available.
        }
    }

    #endregion
}
