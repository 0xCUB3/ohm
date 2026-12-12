using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A Space chosen from a Peek's Open In to keep the Peek's page as a tab of.
public sealed record PeekDestinationChoice(Guid WorkspaceId, Guid SpaceId) : MenuChoice {
    #region Actions - Menus

    /// A row for each Space of the workspace a Peek's page may be kept in:
    /// every unlocked one that stays, named and drawn as the Space.
    internal static IEnumerable<MenuRow> Rows(OhmApp app, Guid workspaceId) {
        if (app.Device.Attached(workspaceId) is not { } workspace) yield break;
        foreach (var space in Window.Showable(workspace.Current).Where(space => !workspace.IsLocked(space)))
            yield return new MenuActionRow(new MenuLiteralTitle(space.Settings.Name), space.MenuIcon,
                new PeekDestinationChoice(workspaceId, space.Id));
    }

    #endregion

    #region Actions - Choosing

    /// Asks the window to keep its Peek's page in the Space, which only the
    /// window can, since the Peek and its page are its own.
    internal override void Perform(MenuTurn turn) {
        if (MenuSpace.Unlocked(turn.App, WorkspaceId, turn.WindowId, SpaceId) is not null)
            turn.Request(new PromotePeekToSpace(SpaceId));
    }

    #endregion
}
