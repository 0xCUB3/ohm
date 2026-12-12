using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Chooses whether that material, and the text on it, reads light or dark.
public sealed record ChooseSurfaceTone(SurfaceTone Tone) : DeviceAppearanceIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) =>
        device.ReviseAppearance(turn.Changes, appearance => appearance with { SurfaceTone = Tone });

    #endregion
}
