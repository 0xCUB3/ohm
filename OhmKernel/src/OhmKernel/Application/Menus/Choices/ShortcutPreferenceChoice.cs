using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Who answers the command `Command`'s keys while a page uses them too,
/// chosen from its shortcut row's menu.
public sealed record ShortcutPreferenceChoice(ShortcutCommand Command, ShortcutPreference Preference) : MenuChoice {
    #region Actions - Menus

    /// A row for each preference `binding`'s command may take, the one it
    /// takes now checked, when a person may choose one for it.
    internal static IEnumerable<MenuRow> Rows(ShortcutBinding binding) => binding.ChoosesPreference
        ? ShortcutPreference.All.Select(preference => new MenuToggleRow(new MenuShortcutPreferenceTitle(preference),
            new SymbolMenuIcon(preference.Symbol), new ShortcutPreferenceChoice(binding.Command, preference),
            binding.Preference == preference))
        : [];

    #endregion

    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (ShortcutMenuAction.Binding(turn.App, Command) is { ChoosesPreference: true })
            turn.Commit(new ChooseShortcutPreference(Command, Preference));
    }

    #endregion
}
