using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// A row that chooses one of a few options shown side by side, as the Mac's
/// segmented pickers do: the options, in order, which of them is chosen now,
/// each option's title, and the intent that chooses it, which picking it
/// commits at once.
/// `TOption` is what the row chooses among, such as a fixed set's members.
internal sealed class SegmentedChoiceRowDescription<TOption> : SettingsRowDescription {
    #region Variables

    private readonly Func<SettingsPageContext, IReadOnlyList<TOption>> options;
    private readonly Func<SettingsPageContext, TOption, bool> isSelected;
    private readonly Func<TOption, SettingsText> title;
    private readonly Func<SettingsPageContext, TOption, Intent> choosing;

    #endregion

    #region Constructors

    internal SegmentedChoiceRowDescription(SettingsItem item, Func<SettingsPageContext, IReadOnlyList<TOption>> options,
        Func<SettingsPageContext, TOption, bool> isSelected, Func<TOption, SettingsText> title,
        Func<SettingsPageContext, TOption, Intent> choosing, Func<SettingsPageContext, bool>? offered = null,
        Func<SettingsPageContext, bool>? enabled = null, Func<SettingsPageContext, SettingsText?>? subtitle = null)
        : base(item, offered, enabled, subtitle) {
        this.options = options;
        this.isSelected = isSelected;
        this.title = title;
        this.choosing = choosing;
    }

    #endregion

    #region Actions - Answering

    protected override SettingsControl Control(SettingsPageContext context) => new SettingsSegmentedControl([
        .. options(context).Select(option => new SettingsOption(title(option), Icon: null, isSelected(context, option),
            new SettingsImmediateCommit(choosing(context, option))))
    ]);

    #endregion
}
