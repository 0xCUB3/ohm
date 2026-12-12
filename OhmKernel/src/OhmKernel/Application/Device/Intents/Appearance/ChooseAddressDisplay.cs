using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Chooses what the address field shows of a page's address while it is not being edited.
public sealed record ChooseAddressDisplay(AddressDisplay Display) : DeviceAppearanceIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) =>
        device.ReviseAppearance(turn.Changes, appearance => appearance with { Address = appearance.Address with { Display = Display } });

    #endregion
}
