using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Lets the Space switcher show Spaces as it does for a person who never
/// chose, as the Space icons group's Reset does.
public sealed record RestoreSpaceIconDisplay() : DeviceAppearanceIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) =>
        device.ReviseAppearance(turn.Changes, appearance => appearance with { SpaceIcons = DeviceAppearance.Default.SpaceIcons });

    #endregion
}
