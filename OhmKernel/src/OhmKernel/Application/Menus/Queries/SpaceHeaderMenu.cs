using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The menu of a Space's header in the window `WindowId`, as the Mac's
/// `BrowserSpaceHeaderActionsMenu` lays it out: what a shell offers here,
/// with private browsing's note in place of the passwords it turns off.
/// Whether the device's Tidy is ready (`TidyIsReady`), and whether it has
/// enough loose tabs to sort (`CanTidy`), are the platform's to say. A locked
/// Space answers no rows.
public sealed record SpaceHeaderMenu(Guid WorkspaceId, Guid WindowId, Guid SpaceId, bool TidyIsReady = false, bool CanTidy = false)
    : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        if (MenuSpace.Unlocked(app, WorkspaceId, WindowId, SpaceId) is not { } scope) return new([]);
        var context = new CommandContext(WindowId, PageId: null, InterfaceLayoutDirection.LeftToRight);
        var platform = scope.Platform;
        var menu = new MenuBuilder().Add(MenuCommandChoice.Row(app, context, ShortcutCommand.NewTab));
        if (platform.SupportsCompactHeaderActions && platform.SupportsMultipleWindows)
            menu.Add(MenuCommandChoice.Row(app, context, ShortcutCommand.NewWindow));
        menu.Add(SpaceMenuAction.NewSavedFolder.Row(scope))
            .Add(MenuCommandChoice.Row(app, context, ShortcutCommand.CollapseAllFolders));
        if (TidyIsReady) menu.Add(SpaceMenuAction.TidyOpenTabs.Row(scope, CanTidy));
        menu.Add(MenuCommandChoice.Row(app, context, ShortcutCommand.ShowHistory));
        if (platform.SupportsCompactHeaderActions && scope.IsPrivate)
            menu.Add(new MenuNoteRow(MenuLabel.PasswordsOffInPrivateBrowsing.Plain(), new SymbolMenuIcon("key.slash")));
        return menu.Add(SpaceMenuAction.ShowPasswords.Row(scope))
            .Add(SpaceMenuAction.ClosePrivateTabs.Row(scope))
            .Add(SpaceMenuAction.OpenSettings.Row(scope))
            .Add(MenuCommandChoice.Row(app, context, ShortcutCommand.ClearOtherTabs))
            .Add(MenuCommandChoice.Row(app, context, ShortcutCommand.ClearAllTabs))
            .Build();
    }

    #endregion
}
