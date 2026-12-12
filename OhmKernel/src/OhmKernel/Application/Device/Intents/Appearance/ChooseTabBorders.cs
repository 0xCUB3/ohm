using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Chooses which tabs wear a border in their color.
public sealed record ChooseTabBorders(TabBorderScope Scope) : DeviceAppearanceIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) =>
        device.ReviseAppearance(turn.Changes, appearance => appearance with { Tabs = appearance.Tabs with { Borders = Scope } });

    #endregion
}
