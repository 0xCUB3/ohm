using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Ends the private session for the native frame that is closing. The core
/// releases the workspace and all of its pages and asks the engines to erase
/// its profiles, including profiles that never had a page in this frame.
public sealed record ClosePrivateWindowWorkspace(Guid WindowId) : Intent {
    #region Actions - Routing

    internal override IReadOnlyList<Change> Route(OhmApp app) =>
        app.Turn(changes => app.ClosePrivateWindowWorkspace(WindowId, changes));

    #endregion
}
