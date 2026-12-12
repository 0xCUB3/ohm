using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A row of the menu of a command's row in the shortcut settings, as the
/// Mac's `BrowserShortcutList.presentActionsMenu` offers it: clearing the
/// command's keys and giving it back its default. Who answers the keys while
/// a page uses them too is chosen from rows of its own. `All` is append-only,
/// since a row travels as its index.
public sealed class ShortcutMenuAction {
    #region Static Variables

    /// Leaves the command without keys, while it has some.
    public static readonly ShortcutMenuAction ClearShortcut = new(name: "clearShortcut", MenuLabel.ClearShortcut,
        symbol: "delete.left", allows: binding => binding.Keys is not null,
        perform: (binding, turn) => turn.Commit(new UnassignShortcut(binding.Command)));

    /// Gives the command back its default keys, once a person chose others.
    public static readonly ShortcutMenuAction ResetToDefault = new(name: "resetToDefault", MenuLabel.ResetToDefault,
        symbol: "arrow.counterclockwise", allows: binding => binding.IsCustomized,
        perform: (binding, turn) => turn.Commit(new ResetShortcut(binding.Command)));

    public static IReadOnlyList<ShortcutMenuAction> All { get; } = [ClearShortcut, ResetToDefault];

    #endregion

    #region Variables

    /// The row's stable name.
    public string Name { get; }

    /// What the row is called.
    public MenuLabel Label { get; }

    /// The SF Symbol beside the row.
    public string Symbol { get; }

    /// Whether the row can run for the command's binding now.
    private readonly Func<ShortcutBinding, bool> allows;

    /// What choosing the row does, in the turn it was chosen in.
    private readonly Action<ShortcutBinding, MenuTurn> perform;

    #endregion

    #region Constructors

    private ShortcutMenuAction(string name, MenuLabel label, string symbol, Func<ShortcutBinding, bool> allows,
        Action<ShortcutBinding, MenuTurn> perform) {
        Name = name;
        Label = label;
        Symbol = symbol;
        this.allows = allows;
        this.perform = perform;
    }

    #endregion

    #region Actions - Lookup

    public static ShortcutMenuAction? Named(string? name) => All.FirstOrDefault(action => action.Name == name);

    /// The keys and preference `command` answers to on this device, which
    /// its row's menu reads, or null when the device does not offer it.
    internal static ShortcutBinding? Binding(OhmApp app, ShortcutCommand command) =>
        app.Device.ShortcutBinding(command, Engines.OfferedCommands(app.RegisteredEngines(), app.Device.Platform));

    #endregion

    #region Actions - Menus

    /// The row for `binding`'s command.
    internal MenuRow Row(ShortcutBinding binding) => new MenuActionRow(Label.Plain(), new SymbolMenuIcon(Symbol),
        new ShortcutMenuChoice(binding.Command, this), allows(binding));

    /// Does what choosing the row asks, while it can run for `binding`.
    internal void Run(ShortcutBinding binding, MenuTurn turn) {
        if (allows(binding)) perform(binding, turn);
    }

    #endregion
}
