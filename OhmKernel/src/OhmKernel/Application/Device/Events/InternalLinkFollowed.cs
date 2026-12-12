using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// The engine deferred a click that the core decided should open in a routed Space.
public sealed record InternalLinkFollowed(Guid PageId, string Url, bool Foreground, InternalLinkRoute Placement, bool SourceIsCurrent)
    : EngineEvent {
    #region Actions - Routing

    /// Opens only the Space chosen for this click. A changed placement asks the person to retry.
    internal override void Route(OhmApp app, Engine engine, ChangeFeed changes) {
        if (engine.Kind != EngineKind.Chromium || app.Pages.Hosted(PageId) is not { } page || !ReferenceEquals(page.Engine, engine)) return;
        if (SourceIsCurrent && page.WindowId == Placement.WindowId && page.SpaceId == Placement.SourceSpaceId
            && app.Device.InternalLinkDestination(page, Url) == Placement.DestinationSpaceId) {
            try {
                Device.OpenRoutedLink(app, changes, page.WorkspaceId, Placement.WindowId, Placement.DestinationSpaceId, app.Ids.Next(),
                    Url, Foreground);
                return;
            } catch (Rejected) {
                // The destination may stop accepting tabs before the session can commit.
            }
        }
        if (app.Device.OpenWindow(Placement.WindowId)?.WorkspaceId == page.WorkspaceId)
            changes.Publish(new PlatformActionRequested(Placement.WindowId, new ShowRejectionNotice(new LinkRouteUnavailable())));
    }

    #endregion
}
