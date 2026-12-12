using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Chooses whether the Space switcher fits its icons to the sidebar or draws them at the scale the person set.
public sealed record ChooseSpaceIconSizing(SpaceIconSizing Sizing) : DeviceAppearanceIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) =>
        device.ReviseAppearance(turn.Changes, appearance => appearance with { SpaceIconSizing = Sizing });

    #endregion
}
