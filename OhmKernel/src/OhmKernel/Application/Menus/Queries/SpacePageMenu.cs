using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The menu of a Space's page header in Settings, as the Mac's
/// `BrowserSettingsSpacePage` lays it out: the Space's menu in Settings, then
/// resetting its look and its artwork's credits. `WindowId` is the window
/// Settings shows in, when it shows in one.
public sealed record SpacePageMenu(Guid WorkspaceId, Guid? WindowId, Guid SpaceId) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        if (MenuSpace.Kept(app, WorkspaceId, WindowId, SpaceId) is not { } scope) return new([]);
        var menu = new MenuBuilder();
        SpaceSettingsMenu.Rows(menu, scope);
        return menu.Separator()
            .Add(SpaceMenuAction.ResetAppearance.Row(scope))
            .Add(SpaceMenuAction.ArtworkCredits.Row(scope))
            .Build();
    }

    #endregion
}
