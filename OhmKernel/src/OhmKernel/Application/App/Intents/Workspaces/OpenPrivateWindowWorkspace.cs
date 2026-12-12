using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Opens or resumes the workspace of the native private frame. Opening a
/// different frame also ends a private session whose close went unreported.
public sealed record OpenPrivateWindowWorkspace(Guid WindowId) : Intent {
    #region Actions - Routing

    internal override IReadOnlyList<Change> Route(OhmApp app) =>
        app.Turn(changes => app.OpenPrivateWindowWorkspace(WindowId, changes));

    #endregion
}
