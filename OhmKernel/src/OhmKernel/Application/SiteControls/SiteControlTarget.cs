using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The document a Site Controls action was offered for, in its owning window and Space.
public sealed record SiteControlTarget(Guid WindowId, Guid PageId, Guid SpaceId, long Documents, SiteOrigin? Origin) {
    #region Actions - Access

    /// Identifies this panel's window and page for a command.
    internal CommandContext CommandContext() => new(WindowId: WindowId, PageId: PageId,
        LayoutDirection: InterfaceLayoutDirection.LeftToRight);

    /// The hosted page if this window may act for it and it still shows this document.
    internal Page Require(OhmApp app) {
        return Current(app) ?? throw new Rejected(new UnknownPage(PageId));
    }

    /// The scoped page, or nothing when the document that offered the action is gone.
    internal Page? Current(OhmApp app) =>
        VisiblePage(app, WindowId, PageId) is { } page && Capture(page) == this ? page : null;

    /// Reads the exact current document for the answer or its later validation.
    internal static SiteControlTarget Capture(Page page) =>
        new(WindowId: page.WindowId, PageId: page.Id, SpaceId: page.SpaceId, Documents: page.SiteControlRevision,
            Origin: page.SiteControlOrigin);

    /// The live page of the window's currently shown, unlocked Space.
    internal static Page? VisiblePage(OhmApp app, Guid windowId, Guid pageId) =>
        VisibleHostedPage(app, windowId, pageId) is { } page
        && (page.SiteControlAddress is not null || page.SiteControlShowsError) ? page : null;

    /// The same ownership check before the engine publishes a committed document.
    internal static Page? VisibleHostedPage(OhmApp app, Guid windowId, Guid pageId) {
        if (app.Device.OpenWindow(windowId) is not { } window || app.Pages.Hosted(pageId) is not { } page
            || window.WorkspaceId != page.WorkspaceId || page.WindowId != windowId || window.ShownSpaceId != page.SpaceId
            || !ReferenceEquals(app.Engines.Registered(page.Engine.Kind), page.Engine)
            || !page.Phase.HoldsEnginePage || app.Pages.Shown(page) is null)
            return null;
        return page;
    }

    #endregion
}
