using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Chooses how much room the sidebar keeps between what it stacks.
public sealed record ChooseSidebarSpacing(SidebarSpacing Spacing) : DeviceAppearanceIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) =>
        device.ReviseAppearance(turn.Changes, appearance => appearance with { SidebarSpacing = Spacing });

    #endregion
}
