using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Puts every choice of one Look and Feel group back as a device starts with
/// it, as the group's Reset does, and leaves every other.
public sealed record ResetLookAndFeelGroup(LookAndFeelGroup Group) : DeviceAppearanceIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) => device.ReviseAppearance(turn.Changes, Group.Restoring);

    #endregion
}
