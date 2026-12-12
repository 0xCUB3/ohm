using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The application menu of a platform without a menu bar, which its window
/// opens from Ohm's mark at its top left, or with Alt alone: the Mac's menu
/// bar (`MainMenuBar`, `BrowserMacMenuBar`) folded into one menu over the
/// window `WindowId` and the page `PageId` it shows. The application menu's
/// rows lead it, About, Check for Updates and Settings, with Quit Ohm
/// ending them as it ends the Mac's application menu, then each menu of the
/// menu bar as a submenu in the Mac's order, with Edit after File and Window
/// after the rest, and the platform's standard rows where the Mac keeps them:
/// text editing and Find under Edit, full screen at the end of View. The Help
/// menu's Getting Started ends it. `IsFullScreen` and `IsMaximized` say what
/// the window is in, which names its rows; `PageFacts` and
/// `CanCheckForUpdates` are as `MainMenuBar` takes them. A platform with a
/// menu bar answers no rows, since its menu bar is `MainMenuBar`.
public sealed record AppMenu(Guid? WindowId, Guid? PageId, CommandPageFacts? PageFacts = null, bool CanCheckForUpdates = true,
    bool IsFullScreen = false, bool IsMaximized = false) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        if (app.Device.Platform.SupportsMenuBar) return new([]);
        var subject = new MenuBarSubject(app, new CommandContext(WindowId, PageId, InterfaceLayoutDirection.LeftToRight, PageFacts));
        var menu = new MenuBuilder()
            .Add(AppMenuAction.About.Row(subject))
            .Add(AppMenuAction.CheckForUpdates.Row(subject, CanCheckForUpdates))
            .Separator()
            .Add(AppMenuAction.Settings.Row(subject))
            .Add(AppMenuAction.StopAllAgents.Row(subject))
            .Separator()
            .Add(StandardMenuAction.Quit.Row())
            .Separator();
        foreach (var shortcuts in ShortcutMenu.All) {
            menu.Submenu(new MenuShortcutMenuTitle(shortcuts), new SymbolMenuIcon(shortcuts.Symbol), commands => {
                MainMenuBar.AddCommands(commands, shortcuts, subject);
                if (shortcuts == ShortcutMenu.View) commands
                    .Add(MenuCommandChoice.Row(app, subject.Context, ShortcutCommand.ToggleReaderMode))
                    .Separator().Add(StandardMenuAction.ToggleFullScreen.Row(IsFullScreen));
            });
            if (shortcuts == ShortcutMenu.File) menu.Submenu(MenuLabel.Edit, "pencil", edit => AddEditing(edit, subject));
        }
        return menu
            .Submenu(MenuLabel.Window, "macwindow", window => window
                .Add(StandardMenuAction.Minimize.Row())
                .Add(StandardMenuAction.Zoom.Row(IsMaximized))
                .Separator()
                .Add(StandardMenuAction.BringAllToFront.Row()))
            .Separator()
            .Add(AppMenuAction.GettingStarted.Row(subject))
            .Build();
    }

    #endregion

    #region Actions - Menus

    /// The Edit menu as the Mac's holds it: Undo and Redo, the clipboard's
    /// rows and Select All, then Find with Ohm's own find bar. The Mac's
    /// text services, such as spelling and substitutions, are its system's.
    private static void AddEditing(MenuBuilder edit, MenuBarSubject subject) => edit
        .Add(StandardMenuAction.Undo.Row())
        .Add(StandardMenuAction.Redo.Row())
        .Separator()
        .Add(StandardMenuAction.Cut.Row())
        .Add(StandardMenuAction.Copy.Row())
        .Add(StandardMenuAction.Paste.Row())
        .Add(StandardMenuAction.PasteAndMatchStyle.Row())
        .Add(StandardMenuAction.Delete.Row())
        .Add(StandardMenuAction.SelectAll.Row())
        .Separator()
        .Submenu(MenuLabel.Find, "magnifyingglass", find => find
            .Add(MenuCommandChoice.Row(subject.App, subject.Context, ShortcutCommand.FindInPage, MenuLabel.FindEllipsis.Plain()))
            .Add(MenuCommandChoice.Row(subject.App, subject.Context, ShortcutCommand.FindNext))
            .Add(MenuCommandChoice.Row(subject.App, subject.Context, ShortcutCommand.FindPrevious)));

    #endregion
}
