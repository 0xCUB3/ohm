using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The menu of a Peek's Open In, as the Mac's `BrowserPeekDestinationMenu`
/// lists it: the Spaces of the workspace `WorkspaceId` its page may be kept
/// in, as tabs.
public sealed record PeekDestinationMenu(Guid WorkspaceId) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) =>
        new MenuBuilder().Add(PeekDestinationChoice.Rows(app, WorkspaceId)).Build();

    #endregion
}
