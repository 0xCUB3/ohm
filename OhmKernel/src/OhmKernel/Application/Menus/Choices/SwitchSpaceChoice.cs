using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Another Space chosen for the window to show, from the Switch Space menu
/// of a locked Space's view.
public sealed record SwitchSpaceChoice(Guid WorkspaceId, Guid SpaceId) : MenuChoice {
    #region Actions - Menus

    /// A row for each other Space of the workspace the window may show,
    /// named and drawn as the Space.
    internal static IEnumerable<MenuRow> Rows(OhmApp app, Guid workspaceId, Guid shownSpaceId) {
        if (app.Device.Attached(workspaceId) is not { } workspace) yield break;
        foreach (var space in Window.Showable(workspace.Current).Where(space => space.Id != shownSpaceId))
            yield return new MenuActionRow(new MenuLiteralTitle(space.Settings.Name), space.MenuIcon,
                new SwitchSpaceChoice(workspaceId, space.Id));
    }

    #endregion

    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (turn.WindowId is { } windowId) turn.Commit(new ShowSpace(windowId, SpaceId));
    }

    #endregion
}
