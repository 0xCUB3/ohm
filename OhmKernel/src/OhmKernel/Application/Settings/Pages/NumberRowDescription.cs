using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// A row whose value is a number chosen with a slider: how to read it, its
/// range and step, how its readout names it, and what the slider sets, which
/// the platform sends back with the number the person picked. Its standard is
/// its default: the row's reset sets it again, as the Mac's
/// `OhmSettingSlider` resets. Numbers of the device's appearance describe
/// themselves, so their rows are made from the member and the readout alone.
internal sealed class NumberRowDescription : SettingsRowDescription {
    #region Variables

    private readonly Func<SettingsPageContext, double> value;
    private readonly double minimum;
    private readonly double maximum;
    private readonly double? step;
    private readonly SettingsReadout readout;
    private readonly SettingsNumberTarget target;

    #endregion

    #region Constructors

    internal NumberRowDescription(SettingsItem item, Func<SettingsPageContext, double> value, double minimum, double maximum,
        double? step, double standard, SettingsReadout readout, SettingsNumberTarget target,
        Func<SettingsPageContext, bool>? offered = null, Func<SettingsPageContext, bool>? enabled = null)
        : base(item, offered, enabled) {
        this.value = value;
        this.minimum = minimum;
        this.maximum = maximum;
        this.step = step;
        this.readout = readout;
        this.target = target;
        Reset = new SettingsRowReset(isDefault: context => value(context) == standard, restoring: _ => target.Setting(standard));
    }

    /// The row of one of the device's appearance numbers.
    internal NumberRowDescription(SettingsItem item, AppearanceNumber number, SettingsReadout readout,
        Func<SettingsPageContext, bool>? offered = null, Func<SettingsPageContext, bool>? enabled = null)
        : this(item, context => number.Value(context.Appearance), number.Minimum, number.Maximum, number.Step, number.Standard, readout,
            new SettingsAppearanceNumberTarget(number), offered, enabled) {
    }

    #endregion

    #region Actions - Answering

    protected override SettingsControl Control(SettingsPageContext context) {
        double now = value(context);
        return new SettingsNumberControl(now, minimum, maximum, step, readout.Of(now, minimum, maximum), readout.Interval,
            readout.Along(minimum, maximum), target);
    }

    #endregion
}
