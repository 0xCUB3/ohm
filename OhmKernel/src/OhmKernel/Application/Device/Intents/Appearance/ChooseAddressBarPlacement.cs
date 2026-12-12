using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Chooses where the windows show a page's address.
public sealed record ChooseAddressBarPlacement(AddressBarPlacement Placement) : DeviceAppearanceIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) =>
        device.ReviseAppearance(turn.Changes, appearance => appearance with { AddressBarPlacement = Placement });

    #endregion
}
