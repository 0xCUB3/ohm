using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Chooses the material the sidebar's layers are drawn with.
public sealed record ChooseSurfaceMaterial(SurfaceMaterial Material) : DeviceAppearanceIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) =>
        device.ReviseAppearance(turn.Changes, appearance => appearance with { SurfaceMaterial = Material });

    #endregion
}
