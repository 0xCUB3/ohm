using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The menu of the empty area of a Space's sidebar in the window `WindowId`,
/// as the Mac's `BrowserSidebarBackgroundAction` lists it. A locked Space
/// answers no rows.
public sealed record SidebarBackgroundMenu(Guid WorkspaceId, Guid WindowId, Guid SpaceId) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        if (MenuSpace.Unlocked(app, WorkspaceId, WindowId, SpaceId) is not { } scope) return new([]);
        var context = new CommandContext(WindowId, PageId: null, InterfaceLayoutDirection.LeftToRight);
        return new MenuBuilder()
            .Add(SpaceMenuAction.EditSpace.Row(scope))
            .Add(MenuCommandChoice.Row(app, context, ShortcutCommand.CollapseAllFolders))
            .Add(SpaceMenuAction.NewSpace.Row(scope))
            .Add(SpaceMenuAction.NewSubSpaceHere.Row(scope))
            .Build();
    }

    #endregion
}
