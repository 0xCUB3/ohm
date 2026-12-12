using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The menu of a Space's row in the manual setup over the workspace
/// `WorkspaceId`, as the Mac's `BrowserSetupSpacesPage.arrangeMenu` lays it
/// out. A Space the setup no longer holds answers no rows.
public sealed record SetupSpaceMenu(Guid WorkspaceId, Guid SpaceId) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        if (SetupSpaceMenuAction.Subject(app, WorkspaceId, SpaceId) is not { } subject) return new([]);
        return new MenuBuilder()
            .Add(SetupSpaceMenuAction.MoveUp.Row(WorkspaceId, subject))
            .Add(SetupSpaceMenuAction.MoveDown.Row(WorkspaceId, subject))
            .Add(SetupSpaceMenuAction.RemoveSpace.Row(WorkspaceId, subject))
            .Build();
    }

    #endregion
}
