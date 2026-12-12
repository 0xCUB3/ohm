using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// One row of a Settings page as the core describes it: its item, when this
/// device offers it, when the person can change it, the line under its title,
/// which is its item's unless the row says it follows the value chosen now,
/// the note beside its control and how it goes back to how it ships, where it
/// has them, and, from each kind of row, the control that shows and changes
/// its value. Any kind of row takes a note and a reset as it is declared.
internal abstract class SettingsRowDescription {
    #region Variables

    /// What the row is.
    internal SettingsItem Item { get; }

    /// How the row goes back to how it ships, or null for a row that has no
    /// default to go back to.
    internal SettingsRowReset? Reset { get; init; }

    /// The quiet note beside the row's control in a page's context, null
    /// while none applies, as "Customized" beside the blocking level; or null
    /// for a row that never has one.
    internal Func<SettingsPageContext, SettingsText?>? Note { get; init; }

    private readonly Func<SettingsPageContext, bool> offered;
    private readonly Func<SettingsPageContext, bool> enabled;
    private readonly Func<SettingsPageContext, SettingsText?> subtitle;

    #endregion

    #region Constructors

    /// A row offered wherever `offered` says, every device when it is null,
    /// enabled wherever `enabled` says, always when it is null, and with the
    /// line `subtitle` reads under its title, its item's when it is null.
    protected SettingsRowDescription(SettingsItem item, Func<SettingsPageContext, bool>? offered,
        Func<SettingsPageContext, bool>? enabled, Func<SettingsPageContext, SettingsText?>? subtitle = null) {
        Item = item;
        this.offered = offered ?? (_ => true);
        this.enabled = enabled ?? (_ => true);
        this.subtitle = subtitle ?? (_ => item.SubtitleText);
    }

    #endregion

    #region Abstract Methods

    /// The control that shows the row's value in `context` and changes it.
    protected abstract SettingsControl Control(SettingsPageContext context);

    #endregion

    #region Actions - Answering

    /// The row as `context` shows it, or null where it is not offered.
    internal SettingsRow? Row(SettingsPageContext context) => offered(context)
        ? new SettingsRow(Item, Item.TitleText, subtitle(context), enabled(context), Control(context), Note?.Invoke(context),
            Reset?.Commit(context))
        : null;

    #endregion
}
