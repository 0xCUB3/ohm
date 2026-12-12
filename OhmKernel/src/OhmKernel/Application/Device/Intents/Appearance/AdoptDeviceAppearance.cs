using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Carries the appearance a platform kept before the core kept it into the
/// device store, once, and publishes the device's appearance. `Legacy` is
/// what the platform kept, read into the core's values, or null where it kept
/// nothing; either way the adoption counts as done, so a later launch never
/// reads the platform's copy again, and that copy stays where it is. Its
/// numbers are held to their ranges as any are. A device that adopted before,
/// or keeps no file, carries nothing and still publishes its appearance, so
/// the platform reads it from launch.
public sealed record AdoptDeviceAppearance(DeviceAppearance? Legacy) : DeviceAppearanceIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) {
        device.Adopt(this);
        turn.Changes.Publish(new DeviceAppearanceChanged(device.Appearance));
    }

    #endregion
}
