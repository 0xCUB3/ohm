using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A folder or group chosen from a tab's menu to file the tab `TabId` into,
/// from Add to Group, Add to Current Tabs Folder or Save in Folder.
public sealed record TabToFolderChoice(Guid WorkspaceId, Guid SpaceId, Guid TabId, Guid FolderId) : MenuChoice {
    #region Actions - Menus

    /// The row that files `subject`'s tab into `folder`, titled `title` beside
    /// `icon`, dimmed while the tab is in it already or the session would
    /// refuse it.
    internal static MenuRow Row(TabMenuSubject subject, FolderState folder, MenuTitle title, MenuIcon icon) =>
        new MenuActionRow(title, icon, new TabToFolderChoice(subject.WorkspaceId, subject.SpaceId, subject.Tab.Id, folder.Id),
            Allows(subject, folder));

    #endregion

    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (TabMenuSubject.Of(turn.App, WorkspaceId, turn.WindowId, SpaceId, TabId, turn.Context.LayoutDirection) is not { } subject
            || subject.Scope.Space.Folders.FirstOrDefault(folder => folder.Id == FolderId) is not { } folder
            || !Allows(subject, folder)) {
            return;
        }
        turn.TryCommit(Filing(subject, folder), announces: false);
    }

    /// Whether the tab can go into `folder`: it is elsewhere, and the session
    /// would take it.
    private static bool Allows(TabMenuSubject subject, FolderState folder) =>
        subject.Tab.FolderId != folder.Id && subject.Scope.Allows(Filing(subject, folder));

    /// Saves one tab into an existing saved folder. Filing in the current
    /// section moves the tab's split as a unit, as Add to Group does.
    private static SessionIntent Filing(TabMenuSubject subject, FolderState folder) =>
        folder.Location.IsDurable
            ? new MoveTab(subject.WorkspaceId, subject.SpaceId, subject.Tab.Id, folder.Location, folder.Id,
                BeforeTabId: null, LeavesSplit: false)
            : new FileTabs(subject.WorkspaceId, subject.WindowId, subject.SpaceId, subject.Selection, folder.Location, folder.Id,
                BeforeTabId: null, BeforeFolderId: null, LeavesSplits: false);

    #endregion
}
