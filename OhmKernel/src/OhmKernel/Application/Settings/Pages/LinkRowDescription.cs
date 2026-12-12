using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// A row that leaves Settings for a page on the web: its title is the row's
/// own, and pressing it commits what `open` answers.
internal sealed class LinkRowDescription : SettingsRowDescription {
    #region Variables

    private readonly Func<SettingsPageContext, SettingsCommit> open;

    #endregion

    #region Constructors

    internal LinkRowDescription(SettingsItem item, Func<SettingsPageContext, SettingsCommit> open,
        Func<SettingsPageContext, bool>? offered = null, Func<SettingsPageContext, bool>? enabled = null)
        : base(item, offered, enabled) {
        this.open = open;
    }

    #endregion

    #region Actions - Answering

    protected override SettingsControl Control(SettingsPageContext context) => new SettingsLinkControl(open(context));

    #endregion
}
