using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The menu of a Space's row in Settings' list of Spaces, as the Mac's
/// `BrowserSettingsSpaceMenu` lays it out. A locked Space keeps the rows that
/// do not need it unlocked, such as turning its lock off and deleting it.
/// `WindowId` is the window Settings shows in, when it shows in one.
public sealed record SpaceSettingsMenu(Guid WorkspaceId, Guid? WindowId, Guid SpaceId) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        if (MenuSpace.Kept(app, WorkspaceId, WindowId, SpaceId) is not { } scope) return new([]);
        var menu = new MenuBuilder();
        Rows(menu, scope);
        return menu.Build();
    }

    /// The rows of `scope`'s Space's menu in Settings, which its page's menu
    /// opens with too.
    internal static void Rows(MenuBuilder menu, MenuSpace scope) {
        menu.Add(SpaceMenuAction.Rename.Row(scope))
            .Add(SpaceMenuAction.EditOhm.Row(scope))
            .Separator()
            .Add(SpaceMenuAction.MoveUp.Row(scope))
            .Add(SpaceMenuAction.MoveDown.Row(scope))
            .Separator();
        GroupRows(menu, scope);
        menu.Separator()
            .Add(SpaceMenuAction.TurnLockOn.ToggleRow(scope, isChecked: false))
            .Add(SpaceMenuAction.TurnLockOff.ToggleRow(scope, isChecked: true))
            .Separator();
        DeletionRows(menu, scope);
    }

    /// The rows that start a Sub-Space of `scope`'s Space, or move it into or
    /// out of a group, as the Mac's `BrowserSpaceGroupMenuItems` lists them.
    internal static void GroupRows(MenuBuilder menu, MenuSpace scope) => menu
        .Add(SpaceMenuAction.NewSubSpace.Row(scope))
        .Add(SpaceMenuAction.SeparateFromPrimary.Row(scope))
        .Submenu(MenuLabel.MakeSubSpaceOf, "square.on.square", groups => groups.Add(JoinSpaceGroupChoice.Rows(scope)));

    /// The rows that delete `scope`'s Space, or a primary with its Sub-Spaces,
    /// as the Mac's `BrowserSpaceDeletionMenuItems` lists them.
    internal static void DeletionRows(MenuBuilder menu, MenuSpace scope) => menu
        .Add(SpaceMenuAction.Delete.Row(scope))
        .Add(SpaceMenuAction.DeleteWithSubSpaces.Row(scope));

    #endregion
}
