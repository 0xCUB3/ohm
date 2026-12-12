using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A row that runs the command `Command`, as `PerformCommand` runs it, in the
/// window and page the choice names.
public sealed record MenuCommandChoice(ShortcutCommand Command) : MenuChoice {
    #region Actions - Menus

    /// The row that runs `command` in the window and page `context` names,
    /// titled as the command names itself in menus, with the keys it answers
    /// to on this device, enabled while the window could run it; or null where
    /// the device or its engines do not offer it.
    internal static MenuRow? Row(OhmApp app, CommandContext context, ShortcutCommand command) =>
        Row(app, context, command, new MenuCommandTitle(command));

    /// The row that runs `command` titled `title`, as `Row` makes it.
    internal static MenuRow? Row(OhmApp app, CommandContext context, ShortcutCommand command, MenuTitle title) {
        var engines = app.RegisteredEngines();
        var platform = app.Device.Platform;
        if (!command.IsOffered(platform, engines.Offered.Contains)) return null;
        var keys = app.Device.ShortcutBinding(command, Engines.OfferedCommands(engines, platform))?.Keys;
        var run = CommandExecution.Create(app, context, new ChangeFeed());
        var choice = new MenuCommandChoice(command);
        if (command.PageToggle(platform, context.PageFacts, run.ShownPage?.Page) is { } toggle) {
            return new MenuToggleRow(new MenuLiteralTitle(toggle.ActionTitle), new SymbolMenuIcon(toggle.Symbol),
                choice, toggle.IsActive, toggle.CanRun && run.Allows(command), keys);
        }
        return new MenuActionRow(title, new SymbolMenuIcon(command.Symbol), choice, run.Allows(command),
            IsDestructive: false, keys, command.IsOptionAlternate);
    }

    #endregion

    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) => turn.Perform(Command);

    #endregion
}
