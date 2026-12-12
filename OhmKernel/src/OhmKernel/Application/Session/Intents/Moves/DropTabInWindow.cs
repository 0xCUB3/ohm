using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Commits a window drop and transfers ownership of the page the host moved
/// in the same turn. A rejected drop leaves both workspaces and the page as they were.
public sealed record DropTabInWindow(Guid WorkspaceId, Guid WindowId, Guid SpaceId, Guid ProfileId, Guid TabId,
    Guid DestinationWindowId, Guid? PageId) : Intent {
    #region Actions - Routing

    internal override IReadOnlyList<Change> Route(OhmApp app) => app.Turn(changes => {
        var source = app.Device.Opened(WindowId);
        var destination = app.Device.Opened(DestinationWindowId);
        var permission = new CanTearOff(WindowId, SpaceId, ProfileId, TabId, null).Answer(app);
        if (source.WorkspaceId != WorkspaceId || source.ShownSpaceId != SpaceId || WindowId == DestinationWindowId || !permission.Allowed)
            throw new Rejected(new TabWindowDropUnavailable(TabId));

        var page = app.Pages.PageForTab(WorkspaceId, WindowId, TabId);
        if (page?.Id != PageId || page is not null && (page.ProfileId != ProfileId || page.SpaceId != SpaceId
            || page.Phase.HoldsEnginePage && page.Phase != PagePhase.Live))
            throw new Rejected(new TabWindowDropUnavailable(TabId));

        var there = app.Pages.Hosting(app.Workspace(destination.WorkspaceId), SpaceId);
        if (there.ProfileId != ProfileId) throw new Rejected(new TabWindowDropUnavailable(TabId));
        if (page is not null) app.Pages.RequireUnowned(destination.WorkspaceId, DestinationWindowId, TabId, page);

        new MoveTabToWindow(WorkspaceId, WindowId, SpaceId, TabId, DestinationWindowId).Commit(app, changes);
        if (page is not null) {
            page.Move(destination.WorkspaceId, SpaceId, TabId, DestinationWindowId);
            changes.Publish(new PageChanged(page.State));
        }
    });

    #endregion
}
