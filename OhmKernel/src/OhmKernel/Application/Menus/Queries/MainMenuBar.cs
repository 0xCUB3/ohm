using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Ohm's part of the menu bar over the window `WindowId` and the page
/// `PageId` it shows, as the Mac's `BrowserMacMenuBar` lays it out: the
/// application's menu, each `ShortcutMenu` with its commands in groups, the
/// Page menu led by Translate Page and ended by a row for each engine the page
/// may move to, then Help. The platform keeps its own standard menus and
/// items around these, such as text editing, windows and full screen.
/// `PageFacts` are the page's live facts the commands read, and whether the
/// device can check for updates now (`CanCheckForUpdates`) is the platform's
/// to say. A platform without a menu bar answers no rows; its window's
/// application menu is `AppMenu`.
public sealed record MainMenuBar(Guid? WindowId, Guid? PageId, CommandPageFacts? PageFacts = null, bool CanCheckForUpdates = true)
    : Query<MenuAnswer> {
    #region Static Variables

    /// What the application menu is called: the product's name, which no
    /// language changes.
    private const string ProductName = "Ohm";

    #endregion

    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        if (!app.Device.Platform.SupportsMenuBar) return new([]);
        var subject = new MenuBarSubject(app, new CommandContext(WindowId, PageId, InterfaceLayoutDirection.LeftToRight, PageFacts));
        var menu = new MenuBuilder()
            .Submenu(new MenuLiteralTitle(ProductName), new SymbolMenuIcon("app"), ohm => ohm
                .Add(AppMenuAction.About.Row(subject))
                .Add(AppMenuAction.CheckForUpdates.Row(subject, CanCheckForUpdates))
                .Separator()
                .Add(AppMenuAction.Settings.Row(subject))
                .Add(AppMenuAction.StopAllAgents.Row(subject)));
        foreach (var shortcuts in ShortcutMenu.All)
            menu.Submenu(new MenuShortcutMenuTitle(shortcuts), new SymbolMenuIcon(shortcuts.Symbol),
                commands => AddCommands(commands, shortcuts, subject));
        return menu.Submenu(MenuLabel.Help, "questionmark.circle", help => help.Add(AppMenuAction.GettingStarted.Row(subject)))
            .Build();
    }

    #endregion

    #region Actions - Menus

    /// Adds the commands of `shortcuts` to `commands` in their groups, with
    /// the rows the menu bar keeps among them: Translate Page leads Page, and
    /// the rows for the page's engine end it.
    internal static void AddCommands(MenuBuilder commands, ShortcutMenu shortcuts, MenuBarSubject subject) {
        if (shortcuts == ShortcutMenu.Page) commands.Add(AppMenuAction.TranslatePage.Row(subject));
        foreach (var group in shortcuts.Groups)
            commands.Separator().Add(group.Select(command => MenuCommandChoice.Row(subject.App, subject.Context, command)));
        if (shortcuts == ShortcutMenu.Page) commands.Separator()
            .Add(subject.Commands.ShownPage is { } page ? PageEngineMenu.Rows(subject.App, page.Page) : []);
    }

    #endregion
}
