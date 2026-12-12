using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Gives selected tabs, pins and the address field one accent, `Value`, or
/// with null lets them follow each Space's accent again, as the Mac's Window
/// group sets both colors to one.
public sealed record SetAppearanceAccent(BrandColor? Value) : DeviceAppearanceIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) =>
        device.ReviseAppearance(turn.Changes,
            appearance => AppearanceColor.All.Aggregate(appearance, (revised, color) => color.Setting(revised, Value)));

    #endregion
}
