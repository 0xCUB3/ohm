using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A folder or group chosen from a selection's Move to Group or Move to
/// Folder to file the picks `Selection` into.
public sealed record SelectionToFolderChoice(Guid WorkspaceId, Guid SpaceId, TabSelection Selection, Guid FolderId)
    : MenuChoice {
    #region Actions - Menus

    /// The row that files `subject`'s picks into `folder`, titled `title`
    /// beside `icon`, dimmed while the session would refuse it.
    internal static MenuRow Row(SelectionMenuSubject subject, FolderState folder, MenuTitle title, MenuIcon icon) =>
        new MenuActionRow(title, icon, new SelectionToFolderChoice(subject.WorkspaceId, subject.SpaceId, subject.Selection,
            folder.Id), subject.Scope.Allows(Filing(subject, folder)));

    #endregion

    #region Actions - Choosing

    /// Files the picks and keeps them selected; a refusal is announced, as
    /// the Mac shows it in the selection's message.
    internal override void Perform(MenuTurn turn) {
        if (SelectionMenuSubject.Of(turn.App, WorkspaceId, turn.WindowId, SpaceId, Selection.TabIds, Selection.FolderIds)
                is not { } subject
            || subject.Scope.Space.Folders.FirstOrDefault(folder => folder.Id == FolderId) is not { } folder) {
            return;
        }
        var before = turn.Mark();
        if (turn.TryCommit(Filing(subject, folder), announces: true)) SidebarReselection.Items.Apply(turn, subject, before);
    }

    private static FileTabs Filing(SelectionMenuSubject subject, FolderState folder) => new(subject.WorkspaceId,
        subject.WindowId, subject.SpaceId, subject.Selection, folder.Location, folder.Id, BeforeTabId: null,
        BeforeFolderId: null, LeavesSplits: false);

    #endregion
}
