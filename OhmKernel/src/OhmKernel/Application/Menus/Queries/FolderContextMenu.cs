using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The menu of a folder's or group's header in the window `WindowId`, the
/// same from its context menu and its `…` button, as the Mac's
/// `BrowserFolderOrganizationMenuContent` lays it out. A locked Space, or a
/// folder that is gone, answers no rows. A platform whose sidebar has a
/// selection engaged asks `SelectionContextMenu` instead.
public sealed record FolderContextMenu(Guid WorkspaceId, Guid WindowId, Guid SpaceId, Guid FolderId) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        if (FolderMenuSubject.Of(app, WorkspaceId, WindowId, SpaceId, FolderId) is not { } subject) return new([]);
        var menu = new MenuBuilder()
            .Add(FolderMenuAction.NewNestedFolder.Row(subject))
            .Add(FolderMenuAction.RenameFolder.Row(subject))
            .Add(FolderMenuAction.RenameGroup.Row(subject))
            .Add(FolderMenuAction.FolderIcon.Row(subject))
            .Add(FolderMenuAction.FolderColor.Row(subject))
            .Add(FolderMenuAction.GroupColor.Row(subject))
            .Add(FolderMenuAction.ConvertToGroup.Row(subject))
            .Add(FolderMenuAction.ConvertToFolder.Row(subject))
            .Add(FolderMenuAction.MoveToSavedTabs.Row(subject))
            .Add(FolderMenuAction.MoveGroupToSavedTabs.Row(subject))
            .Add(FolderMenuAction.MoveToCurrentTabs.Row(subject));
        if (subject.Kind.HoldsFolders) {
            menu.Submenu(MenuLabel.MoveToFolder, "folder.badge.gearshape", folders => folders
                .Add(FolderMenuAction.MoveToTopLevel.Row(subject))
                .Separator()
                .Add(FolderToFolderChoice.Rows(subject)));
        }
        menu.Submenu(MenuLabel.MoveToSpace, "square.grid.2x2", destinations => {
            foreach (var run in subject.Scope.Destinations)
                destinations.Separator().Add(run.Select(destination => FolderToSpaceChoice.Row(subject, destination)));
        });
        return menu.Separator()
            .Add(FolderMenuAction.ArchiveTabs.Row(subject))
            .Separator()
            .Add(FolderMenuAction.DeleteFolder.Row(subject))
            .Add(FolderMenuAction.Ungroup.Row(subject))
            .Separator()
            .Add(FolderMenuAction.AddToSelection.Row(subject))
            .Add(FolderMenuAction.SelectAllItems.Row(subject))
            .Build();
    }

    #endregion
}
