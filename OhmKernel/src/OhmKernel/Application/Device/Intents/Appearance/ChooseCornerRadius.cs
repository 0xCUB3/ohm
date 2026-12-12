using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Gives tabs, pins and the other sidebar rows a preset's corner radius.
public sealed record ChooseCornerRadius(CornerRadiusPreset Preset) : DeviceAppearanceIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) =>
        device.ReviseAppearance(turn.Changes, appearance => appearance with { CornerRadius = Preset.Radius });

    #endregion
}
