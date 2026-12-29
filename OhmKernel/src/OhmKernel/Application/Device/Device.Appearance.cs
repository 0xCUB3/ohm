using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// How Ohm looks on this device, which the device store keeps and never
/// syncs.
internal sealed partial class Device {
    #region Variables

    private DeviceAppearance appearance = DeviceAppearance.Default;

    internal DeviceAppearance Appearance {
        get {
            lock (gate) return appearance;
        }
    }

    #endregion

    #region Actions - Appearance intents

    /// Runs one appearance intent, publishing what it changed.
    public void Handle(DeviceAppearanceIntent intent, DeviceTurn turn) => intent.Apply(this, turn);

    /// Keeps the appearance `revise` makes of the device's own, every number
    /// held to its range and step, and publishes it when it changed.
    internal void ReviseAppearance(ChangeFeed changes, Func<DeviceAppearance, DeviceAppearance> revise) {
        lock (gate) {
            var revised = revise(appearance).Bounded();
            if (revised.Equals(appearance)) return;
            appearance = revised;
            storage?.EnqueueDevice(Records());
            changes.Publish(new DeviceAppearanceChanged(appearance));
        }
    }

    #endregion
}
