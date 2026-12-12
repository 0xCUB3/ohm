using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Turns one on-or-off choice of this device's appearance on or off.
public sealed record SetAppearanceSwitch(AppearanceSwitch Choice, bool IsOn) : DeviceAppearanceIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) =>
        device.ReviseAppearance(turn.Changes, appearance => Choice.Setting(appearance, IsOn));

    #endregion
}
