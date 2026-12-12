using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The menu of a tab's row or pinned tile in the window `WindowId`, as the
/// Mac's `BrowserTabOrganizationMenuContent` lays it out. `IsShared` says
/// whether the tab takes part in tab sharing. The platform also reports
/// residency for native views, which have no engine page.
/// A locked Space, or a tab that is gone, answers no rows. A platform whose
/// sidebar has a selection engaged asks `SelectionContextMenu` instead.
public sealed record TabContextMenu(Guid WorkspaceId, Guid WindowId, Guid SpaceId, Guid TabId,
    InterfaceLayoutDirection LayoutDirection, bool IsShared = false, bool IsNativeResident = false) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        if (TabMenuSubject.Of(app, WorkspaceId, WindowId, SpaceId, TabId, LayoutDirection, IsNativeResident) is not { } subject)
            return new([]);
        var space = subject.Scope.Space;
        var menu = new MenuBuilder();
        if (IsShared) menu.Add(TabMenuAction.StopSharing.Row(subject)).Separator();
        menu.Add(TabMenuAction.CopyLinkUrl.Row(subject)).Separator();
        menu.Add(TabMenuAction.Rename.Row(subject)).Separator();
        if (!subject.Tab.IsStartPage) EditRows(menu, subject);
        menu.Separator()
            .Add(TabMenuAction.Pin.Row(subject))
            .Add(TabMenuAction.Unpin.Row(subject))
            .Add(TabMenuAction.Unsave.Row(subject))
            .Add(TabMenuAction.Save.Row(subject));
        if (TabMenuAction.Organizes(subject)) {
            var current = space.FolderChoices(TabPlacement.Current);
            menu.Submenu(MenuLabel.AddToGroup, "rectangle.stack.badge.plus", group => group
                .Add(TabMenuAction.NewGroup.Row(subject))
                .Separator()
                .Add(FolderRows(subject, current, FolderKind.Group)));
            menu.Submenu(MenuLabel.AddToCurrentTabsFolder, "folder.badge.plus", folder => folder
                .Add(TabMenuAction.NewFolder.Row(subject))
                .Separator()
                .Add(FolderRows(subject, current, FolderKind.Folder)));
        }
        menu.Add(TabMenuAction.RemoveFromFolder.Row(subject))
            .Add(TabMenuAction.RemoveFromGroup.Row(subject))
            .Submenu(MenuLabel.SaveInFolder, "folder", saved => saved
                .Add(TabMenuAction.NewSavedFolder.Row(subject))
                .Add(TabMenuAction.SaveToSavedTabs.Row(subject))
                .Separator()
                .Add(space.FolderChoices(TabPlacement.Saved).Select(choice => TabToFolderChoice.Row(subject, choice.Folder,
                    new MenuLiteralTitle(choice.PathTitle), choice.Folder.MenuArtwork))))
            .Add(TabMenuAction.MoveToCurrentTabs.Row(subject))
            .Submenu(MenuLabel.MoveToSpace, "square.grid.2x2", destinations => {
                foreach (var run in subject.Scope.Destinations)
                    destinations.Separator().Add(run.Select(destination => TabToSpaceChoice.Row(subject, destination)));
            });
        return menu.Separator()
            .Add(TabMenuAction.SplitWithCurrentTab.Row(subject))
            .Add(TabMenuAction.MoveLeft.Row(subject))
            .Add(TabMenuAction.MoveRight.Row(subject))
            .Add(TabMenuAction.RemoveFromSplit.Row(subject))
            .Separator()
            .Add(TabMenuAction.KeepLoaded.Row(subject))
            .Add(TabMenuAction.StopKeepingLoaded.Row(subject))
            .Add(TabMenuAction.Unload.Row(subject))
            .Add(TabMenuAction.PutPageAway.Row(subject))
            .Add(TabMenuAction.Duplicate.Row(subject))
            .Add(TabMenuAction.Close.Row(subject))
            .Add(TabMenuAction.Delete.Row(subject))
            .Separator()
            .Add(TabMenuAction.AddToSelection.Row(subject))
            .Add(TabMenuAction.SelectAllTabs.Row(subject))
            .Build();
    }

    /// The saved address's rows in an Edit Tab submenu, before the icon's,
    /// for a tab that keeps one; otherwise the icon's rows alone.
    private static void EditRows(MenuBuilder menu, TabMenuSubject subject) {
        MenuRow?[] icon = [
            TabMenuAction.PullNewIcon.Row(subject), TabMenuAction.ClearIcon.Row(subject), TabMenuAction.ChangeIcon.Row(subject)
        ];
        if (!TabMenuAction.EditsSavedAddress(subject)) {
            menu.Add(icon);
            return;
        }
        menu.Submenu(MenuLabel.EditTab, "pencil", edit => edit
            .Add(TabMenuAction.ReplaceWithCurrentUrl.Row(subject))
            .Add(TabMenuAction.ReturnToSavedUrl.Row(subject))
            .Separator()
            .Add(icon));
    }

    /// A row for each of `choices` of `kind`, titled by its own name.
    private static IEnumerable<MenuRow> FolderRows(TabMenuSubject subject,
        IReadOnlyList<(FolderState Folder, string PathTitle)> choices, FolderKind kind) =>
        choices.Where(choice => FolderKind.Of(choice.Folder) == kind)
            .Select(choice => TabToFolderChoice.Row(subject, choice.Folder, new MenuLiteralTitle(choice.Folder.Title),
                kind.Icon(choice.Folder)));

    #endregion
}
