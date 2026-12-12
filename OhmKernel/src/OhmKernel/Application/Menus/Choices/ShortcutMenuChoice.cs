using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A shortcut row's menu row `Action` chosen for the command `Command`.
public sealed record ShortcutMenuChoice(ShortcutCommand Command, ShortcutMenuAction Action) : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (ShortcutMenuAction.Binding(turn.App, Command) is { } binding) Action.Run(binding, turn);
    }

    #endregion
}
