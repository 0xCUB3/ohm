using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Opens Ohm Setup starting on `Entry`, as Advanced's Setup actions do. The
/// window in use performs it, through `PresentSetup`.
public sealed record OpenSetup(SetupEntry Entry) : Intent {
    #region Actions - Routing

    internal override IReadOnlyList<Change> Route(OhmApp app) {
        ArgumentNullException.ThrowIfNull(Entry);
        return app.Turn(changes => changes.Publish(new PlatformActionRequested(WindowId: null, new PresentSetup(Entry))));
    }

    #endregion
}
