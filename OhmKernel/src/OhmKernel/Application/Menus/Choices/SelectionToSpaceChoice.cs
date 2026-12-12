using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Another Space chosen from a selection's Move to Space to move the picked
/// tabs `Selection` to, which the window follows them to when the person's
/// link preferences say so.
public sealed record SelectionToSpaceChoice(Guid WorkspaceId, Guid SpaceId, TabSelection Selection, Guid DestinationSpaceId)
    : MenuChoice {
    #region Actions - Menus

    /// The row that moves `subject`'s picks to `destination`, named and drawn
    /// as the Space, dimmed while the session would refuse it.
    internal static MenuRow Row(SelectionMenuSubject subject, SpaceState destination) => new MenuActionRow(
        new MenuLiteralTitle(destination.Settings.Name), destination.MenuIcon,
        new SelectionToSpaceChoice(subject.WorkspaceId, subject.SpaceId, subject.Selection, destination.Id),
        subject.Scope.Allows(Moving(subject, destination.Id)));

    #endregion

    #region Actions - Choosing

    /// Moves the picks and clears the selection, since they left the list; a
    /// refusal is announced.
    internal override void Perform(MenuTurn turn) {
        if (SelectionMenuSubject.Of(turn.App, WorkspaceId, turn.WindowId, SpaceId, Selection.TabIds, Selection.FolderIds)
                is not { } subject
            || !subject.Scope.Destinations.Any(run => run.Any(space => space.Id == DestinationSpaceId))) {
            return;
        }
        var before = turn.Mark();
        if (turn.TryCommit(Moving(subject, DestinationSpaceId), announces: true))
            SidebarReselection.Cleared.Apply(turn, subject, before);
    }

    private static MoveTabsToSpace Moving(SelectionMenuSubject subject, Guid destinationId) => new(subject.WorkspaceId,
        subject.WindowId, subject.SpaceId, subject.Selection, destinationId);

    #endregion
}
