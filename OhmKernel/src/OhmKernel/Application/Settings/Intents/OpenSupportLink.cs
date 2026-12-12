using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Opens the community or support page `Link` names in a tab, as About's
/// Community and support rows do. The window in use performs it, through
/// `OpenWebLink`.
public sealed record OpenSupportLink(SupportLink Link) : Intent {
    #region Actions - Routing

    internal override IReadOnlyList<Change> Route(OhmApp app) {
        ArgumentNullException.ThrowIfNull(Link);
        return app.Turn(changes => changes.Publish(new PlatformActionRequested(WindowId: null, new OpenWebLink(Link.Url))));
    }

    #endregion
}
