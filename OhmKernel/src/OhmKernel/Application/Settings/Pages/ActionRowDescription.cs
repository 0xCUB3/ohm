using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// A row that is a button: the SF Symbol drawn beside its title, which is
/// the row's own, whether it is destructive, what pressing it commits, and
/// whether it stands at the row's end.
internal sealed class ActionRowDescription : SettingsRowDescription {
    #region Variables

    private readonly string? symbol;
    private readonly bool isDestructive;
    private readonly bool standsAtEnd;
    private readonly Func<SettingsPageContext, SettingsCommit> action;

    #endregion

    #region Constructors

    internal ActionRowDescription(SettingsItem item, Func<SettingsPageContext, SettingsCommit> action, string? symbol = null,
        bool isDestructive = false, Func<SettingsPageContext, bool>? offered = null, Func<SettingsPageContext, bool>? enabled = null,
        bool standsAtEnd = false)
        : base(item, offered, enabled) {
        this.action = action;
        this.symbol = symbol;
        this.isDestructive = isDestructive;
        this.standsAtEnd = standsAtEnd;
    }

    #endregion

    #region Actions - Answering

    protected override SettingsControl Control(SettingsPageContext context) =>
        new SettingsActionControl(Item.TitleText, symbol, isDestructive, action(context), standsAtEnd);

    #endregion
}
