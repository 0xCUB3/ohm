using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Chooses how the Space switcher shows Spaces.
public sealed record ChooseSpaceIconDisplay(SpaceIconDisplay Display) : DeviceAppearanceIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) =>
        device.ReviseAppearance(turn.Changes, appearance => appearance with { SpaceIcons = Display });

    #endregion
}
