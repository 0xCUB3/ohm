using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The menu of a Space's ohm in the row of its group's ohms on a Settings
/// page, as the Mac's `BrowserSpaceGroupOhmRow` lays it out: a Sub-Space
/// moves among the others, and every ohm moves into or out of a group or is
/// deleted. `WindowId` is the window Settings shows in, when it shows in one.
public sealed record SpaceGroupOhmMenu(Guid WorkspaceId, Guid? WindowId, Guid SpaceId) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        if (MenuSpace.Kept(app, WorkspaceId, WindowId, SpaceId) is not { } scope) return new([]);
        var menu = new MenuBuilder()
            .Add(SpaceMenuAction.MoveLeft.Row(scope))
            .Add(SpaceMenuAction.MoveRight.Row(scope))
            .Separator();
        SpaceSettingsMenu.GroupRows(menu, scope);
        menu.Separator();
        SpaceSettingsMenu.DeletionRows(menu, scope);
        return menu.Build();
    }

    #endregion
}
