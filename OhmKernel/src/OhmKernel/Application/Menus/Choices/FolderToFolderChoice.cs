using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Another folder chosen from a folder's Move to Folder to move the folder
/// `FolderId` into, with everything it holds.
public sealed record FolderToFolderChoice(Guid WorkspaceId, Guid SpaceId, Guid FolderId, Guid DestinationFolderId) : MenuChoice {
    #region Actions - Menus

    /// The rows that move `subject`'s folder into each other folder the core
    /// would take it into, saved folders first, each named by its section and
    /// the folders around it, as the Mac's `moveDestinations` lists them; the
    /// folder that holds it now is dimmed.
    internal static IEnumerable<MenuRow> Rows(FolderMenuSubject subject) {
        var space = subject.Scope.Space;
        var excluded = space.FolderAndDescendants(subject.Folder.Id);
        foreach (var (destination, path) in space.FolderChoices(TabPlacement.Saved, TabPlacement.Current)) {
            if (excluded.Contains(destination.Id) || !subject.Scope.Allows(Moving(subject, destination))) continue;
            var section = destination.Location == TabPlacement.Saved ? MenuLabel.SavedTabs : MenuLabel.CurrentTabs;
            yield return new MenuActionRow(MenuLabel.FolderPath.WithPair(section.Plain(), path), destination.MenuArtwork,
                new FolderToFolderChoice(subject.WorkspaceId, subject.SpaceId, subject.Folder.Id, destination.Id),
                subject.Folder.ParentId != destination.Id);
        }
    }

    #endregion

    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (FolderMenuSubject.Of(turn.App, WorkspaceId, turn.WindowId, SpaceId, FolderId) is not { Kind.HoldsFolders: true } subject
            || subject.Folder.ParentId == DestinationFolderId
            || subject.Scope.Space.Folders.FirstOrDefault(folder => folder.Id == DestinationFolderId) is not { } destination
            || subject.Scope.Space.FolderAndDescendants(subject.Folder.Id).Contains(destination.Id)) {
            return;
        }
        turn.TryCommit(Moving(subject, destination), announces: false);
    }

    private static MoveFolder Moving(FolderMenuSubject subject, FolderState destination) => new(subject.WorkspaceId,
        subject.SpaceId, subject.Folder.Id, destination.Location, destination.Id, BeforeFolderId: null, BeforeTabId: null);

    #endregion
}
