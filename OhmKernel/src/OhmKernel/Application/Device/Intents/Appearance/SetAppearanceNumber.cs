using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Sets one number of this device's appearance to `Value`, held to the
/// number's range and step; a value that is not a number puts back its
/// standard.
public sealed record SetAppearanceNumber(AppearanceNumber Number, double Value) : DeviceAppearanceIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) =>
        device.ReviseAppearance(turn.Changes, appearance => Number.Setting(appearance, Value));

    #endregion
}
