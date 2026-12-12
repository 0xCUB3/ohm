using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Chooses how a tab shows a status its page is in.
public sealed record ChooseTabStatusStyle(TabStatusStyle Style) : DeviceAppearanceIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) =>
        device.ReviseAppearance(turn.Changes, appearance => appearance with { Tabs = appearance.Tabs with { StatusStyle = Style } });

    #endregion
}
