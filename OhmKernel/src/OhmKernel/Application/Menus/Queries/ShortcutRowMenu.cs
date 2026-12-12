using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The menu of a command's row in the shortcut settings, as the Mac's
/// `BrowserShortcutList.presentActionsMenu` lays it out: clearing its keys,
/// giving back its default, and, for a command a person may choose it for,
/// who answers its keys while a website uses them too. A command this device
/// does not offer answers no rows.
public sealed record ShortcutRowMenu(ShortcutCommand Command) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        if (ShortcutMenuAction.Binding(app, Command) is not { } binding) return new([]);
        var menu = new MenuBuilder()
            .Add(ShortcutMenuAction.ClearShortcut.Row(binding))
            .Add(ShortcutMenuAction.ResetToDefault.Row(binding));
        if (binding.ChoosesPreference) {
            menu.Separator()
                .Add(new MenuSectionHeaderRow(MenuLabel.WhenWebsiteUsesTheseKeys.Plain()))
                .Add(ShortcutPreferenceChoice.Rows(binding));
        }
        return menu.Build();
    }

    #endregion
}
