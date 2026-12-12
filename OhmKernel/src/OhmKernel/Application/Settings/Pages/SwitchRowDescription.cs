using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// A row whose value is on or off: how to read it and the intent that sets
/// it, which turning the switch the other way commits at once. Switches of
/// the app's preferences, the device's appearance and its link preferences
/// each describe themselves, so their rows are made from the member alone.
internal sealed class SwitchRowDescription : SettingsRowDescription {
    #region Variables

    private readonly Func<SettingsPageContext, bool> isOn;
    private readonly Func<SettingsPageContext, bool, Intent> setting;

    #endregion

    #region Constructors

    internal SwitchRowDescription(SettingsItem item, Func<SettingsPageContext, bool> isOn,
        Func<SettingsPageContext, bool, Intent> setting, Func<SettingsPageContext, bool>? offered = null,
        Func<SettingsPageContext, bool>? enabled = null) : base(item, offered, enabled) {
        this.isOn = isOn;
        this.setting = setting;
    }

    /// The row of one of the app's on-or-off preferences.
    internal SwitchRowDescription(SettingsItem item, AppPreferenceSwitch choice, Func<SettingsPageContext, bool>? offered = null)
        : this(item, context => choice.IsOn(context.Preferences),
            (context, on) => new SetAppPreferenceSwitch(context.PreferencesWorkspaceId, choice, on), offered) {
    }

    /// The row of one of the device's on-or-off appearance choices.
    internal SwitchRowDescription(SettingsItem item, AppearanceSwitch choice, Func<SettingsPageContext, bool>? offered = null,
        Func<SettingsPageContext, bool>? enabled = null)
        : this(item, context => choice.IsOn(context.Appearance), (_, on) => new SetAppearanceSwitch(choice, on), offered, enabled) {
    }

    /// The row of one of the device's on-or-off link preferences.
    internal SwitchRowDescription(SettingsItem item, LinkBehavior behavior, Func<SettingsPageContext, bool>? offered = null)
        : this(item, context => behavior.IsOn(context.Links), (_, on) => new SetLinkBehavior(behavior, on), offered) {
    }

    #endregion

    #region Actions - Answering

    protected override SettingsControl Control(SettingsPageContext context) {
        bool on = isOn(context);
        return new SettingsSwitchControl(on, new SettingsImmediateCommit(setting(context, !on)));
    }

    #endregion
}
