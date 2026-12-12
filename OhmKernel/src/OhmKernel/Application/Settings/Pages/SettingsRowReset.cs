using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// How a Settings row goes back to how it ships, as the Mac's
/// `OhmResettableSetting` says it: whether the row holds its default in a
/// page's context, and the intent that puts it back, which its reset sends at
/// once. A row answers its reset only while it has moved off its default.
internal sealed class SettingsRowReset {
    #region Variables

    private readonly Func<SettingsPageContext, bool> isDefault;
    private readonly Func<SettingsPageContext, Intent> restoring;

    #endregion

    #region Constructors

    /// The reset of a row that holds its default wherever `isDefault` says,
    /// and that `restoring` puts back.
    internal SettingsRowReset(Func<SettingsPageContext, bool> isDefault, Func<SettingsPageContext, Intent> restoring) {
        this.isDefault = isDefault;
        this.restoring = restoring;
    }

    #endregion

    #region Actions - Answering

    /// What pressing the row's reset commits in `context`, or null while the
    /// row holds its default.
    internal SettingsCommit? Commit(SettingsPageContext context) =>
        isDefault(context) ? null : new SettingsImmediateCommit(restoring(context));

    #endregion
}
