using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A group chosen from a Space's Make Sub-Space of, by its primary
/// `PrimaryId`, for the Space `SpaceId` to join once the person confirms.
public sealed record JoinSpaceGroupChoice(Guid WorkspaceId, Guid SpaceId, Guid PrimaryId) : MenuChoice {
    #region Actions - Menus

    /// A row for each other group `scope`'s Space may join, by its primary's
    /// name and ohm, as the Mac's `joinableGroups` lists them: every other
    /// primary the session would take the Space into, outside private
    /// browsing.
    internal static IEnumerable<MenuRow> Rows(MenuSpace scope) {
        if (scope.IsPrivate) yield break;
        foreach (var primary in scope.Session.StayingSpaces) {
            if (!Joins(scope, primary)) continue;
            yield return new MenuActionRow(new MenuLiteralTitle(primary.Settings.Name), primary.MenuIcon,
                new JoinSpaceGroupChoice(scope.WorkspaceId, scope.Space.Id, primary.Id));
        }
    }

    #endregion

    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (MenuSpace.Kept(turn.App, WorkspaceId, turn.WindowId, SpaceId) is not { IsPrivate: false } scope
            || scope.Session.Space(PrimaryId) is not { } primary || !Joins(scope, primary)) {
            return;
        }
        if (scope.Session.GroupOf(primary.Id)?.JoinQuestion(WorkspaceId, scope.Space) is { } action)
            turn.Request(action);
    }

    /// Whether `scope`'s Space may join the group `primary` leads: it is
    /// another group's primary, and the session would take the join.
    private static bool Joins(MenuSpace scope, SpaceState primary) => primary.PrimaryId is null && primary.Id != scope.Space.Id
        && primary.Id != scope.Space.PrimaryId && scope.Allows(new JoinSpace(scope.WorkspaceId, scope.Space.Id, primary.Id));

    #endregion
}
