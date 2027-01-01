using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Another Space chosen from a tab's Move to Space to move the tab `TabId`
/// to.
public sealed record TabToSpaceChoice(Guid WorkspaceId, Guid SpaceId, Guid TabId, Guid DestinationSpaceId) : MenuChoice {
    #region Actions - Menus

    /// The row that moves `subject`'s tab to `destination`, named and drawn
    /// as the Space, dimmed while the session would refuse it.
    internal static MenuRow Row(TabMenuSubject subject, SpaceState destination) => new MenuActionRow(
        new MenuLiteralTitle(destination.Settings.Name), destination.MenuIcon,
        new TabToSpaceChoice(subject.WorkspaceId, subject.SpaceId, subject.Tab.Id, destination.Id),
        subject.Scope.Allows(Moving(subject, destination.Id)));

    #endregion

    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (TabMenuSubject.Of(turn.App, WorkspaceId, turn.WindowId, SpaceId, TabId, turn.Context.LayoutDirection) is not { } subject
            || !subject.Scope.Destinations.Any(run => run.Any(space => space.Id == DestinationSpaceId))) {
            return;
        }
        turn.TryCommit(Moving(subject, DestinationSpaceId), announces: false);
    }

    private static MoveTabToSpace Moving(TabMenuSubject subject, Guid destinationId) => new(subject.WorkspaceId, subject.WindowId,
        subject.SpaceId, subject.Tab.Id, destinationId, Placement: null, FolderId: null, BeforeTabId: null,
        BeforeFolderId: null);

    #endregion
}
