namespace OhmKernel.Contracts;

/// One custom color of this device's appearance, which follows each Space's
/// accent until the person sets one: the accent selected tabs and pins wear,
/// and the one the address field wears. The Mac's Window group sets both to
/// one color. The device store names a color by its `Name`, so a name never
/// changes, and a color travels as its index in `All`, so `All` is
/// append-only.
public sealed class AppearanceColor {
    #region Static Variables

    public static readonly AppearanceColor TabColor = new(name: "tabs", read: appearance => appearance.Tabs.Color,
        setting: (appearance, color) => appearance with { Tabs = appearance.Tabs with { Color = color } });

    public static readonly AppearanceColor AddressColor = new(name: "address", read: appearance => appearance.Address.Color,
        setting: (appearance, color) => appearance with { Address = appearance.Address with { Color = color } });

    public static IReadOnlyList<AppearanceColor> All { get; } = [TabColor, AddressColor];

    #endregion

    #region Variables

    public string Name { get; }

    private readonly Func<DeviceAppearance, BrandColor?> read;
    private readonly Func<DeviceAppearance, BrandColor?, DeviceAppearance> setting;

    #endregion

    #region Constructors

    private AppearanceColor(string name, Func<DeviceAppearance, BrandColor?> read,
        Func<DeviceAppearance, BrandColor?, DeviceAppearance> setting) {
        Name = name;
        this.read = read;
        this.setting = setting;
    }

    #endregion

    #region Actions - Lookup

    public static AppearanceColor? Named(string? name) => All.FirstOrDefault(color => color.Name == name);

    #endregion

    #region Actions - Values

    /// The color `appearance` holds, or null where it follows each Space's.
    internal BrandColor? Value(DeviceAppearance appearance) => read(appearance);

    /// `appearance` holding `color`, its channels held to what a color has,
    /// or following each Space's accent again for null or a color that is
    /// not one.
    internal DeviceAppearance Setting(DeviceAppearance appearance, BrandColor? color) => setting(appearance, Bounded(color));

    /// `appearance` with the color it holds held as `Setting` holds one.
    internal DeviceAppearance Bounding(DeviceAppearance appearance) => Setting(appearance, Value(appearance));

    private static BrandColor? Bounded(BrandColor? color) =>
        color is not { } given || !double.IsFinite(given.Red) || !double.IsFinite(given.Green) || !double.IsFinite(given.Blue)
            || !double.IsFinite(given.Alpha)
            ? null
            : new BrandColor(Math.Clamp(given.Red, 0, 1), Math.Clamp(given.Green, 0, 1), Math.Clamp(given.Blue, 0, 1),
                Math.Clamp(given.Alpha, 0, 1));

    #endregion
}
