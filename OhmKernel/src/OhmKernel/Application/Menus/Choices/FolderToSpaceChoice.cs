using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Another Space chosen from a folder's Move to Space to move the folder
/// `FolderId` to, with everything it holds.
public sealed record FolderToSpaceChoice(Guid WorkspaceId, Guid SpaceId, Guid FolderId, Guid DestinationSpaceId) : MenuChoice {
    #region Actions - Menus

    /// The row that moves `subject`'s folder to `destination`, named and
    /// drawn as the Space, dimmed while the session would refuse it.
    internal static MenuRow Row(FolderMenuSubject subject, SpaceState destination) => new MenuActionRow(
        new MenuLiteralTitle(destination.Settings.Name), destination.MenuIcon,
        new FolderToSpaceChoice(subject.WorkspaceId, subject.SpaceId, subject.Folder.Id, destination.Id),
        subject.Scope.Allows(Moving(subject, destination.Id)));

    #endregion

    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (FolderMenuSubject.Of(turn.App, WorkspaceId, turn.WindowId, SpaceId, FolderId) is not { } subject
            || !subject.Scope.Destinations.Any(run => run.Any(space => space.Id == DestinationSpaceId))) {
            return;
        }
        turn.TryCommit(Moving(subject, DestinationSpaceId), announces: false);
    }

    private static MoveFolderToSpace Moving(FolderMenuSubject subject, Guid destinationId) => new(subject.WorkspaceId,
        subject.WindowId, subject.SpaceId, subject.Folder.Id, destinationId);

    #endregion
}
