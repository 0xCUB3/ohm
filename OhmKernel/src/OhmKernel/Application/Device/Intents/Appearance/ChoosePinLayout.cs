using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Chooses how many pins a row of the pinned grid holds.
public sealed record ChoosePinLayout(PinLayout Layout) : DeviceAppearanceIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) =>
        device.ReviseAppearance(turn.Changes, appearance => appearance with { PinLayout = Layout });

    #endregion
}
