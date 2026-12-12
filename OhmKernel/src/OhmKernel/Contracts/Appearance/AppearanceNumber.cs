namespace OhmKernel.Contracts;

/// One number of this device's appearance a person sets with a slider or a
/// preset: its range, the step it moves in, its standard value, and where in
/// a `DeviceAppearance` it lives. The ranges, steps and standards are the
/// Mac's, in the Mac's units. Settings name a number by its `Name`, so a name
/// never changes, and a number travels as its index in `All`, so `All` is
/// append-only.
public sealed class AppearanceNumber {
    #region Static Variables

    /// The decimal places a snapped value keeps, so a step such as 0.05 lands
    /// exactly rather than a hair off.
    private const int SnappedDigits = 9;

    /// How round tabs, pins and the other sidebar rows are, in points.
    public static readonly AppearanceNumber CornerRadius = new(name: "cornerRadius", minimum: 0, maximum: 40, step: null, standard: 10,
        read: appearance => appearance.CornerRadius, setting: (appearance, value) => appearance with { CornerRadius = value });

    /// How wide the frame around every page is, in points; zero runs pages
    /// to the window's edges.
    public static readonly AppearanceNumber WindowBorderWidth = new(name: "windowBorderWidth", minimum: 0, maximum: 10, step: null,
        standard: 8, read: appearance => appearance.WindowBorderWidth,
        setting: (appearance, value) => appearance with { WindowBorderWidth = value });

    /// How far a dark appearance dims each Space's colors toward charcoal,
    /// from none to all the way.
    public static readonly AppearanceNumber DarkSpaceDimming = new(name: "darkSpaceDimming", minimum: 0, maximum: 1, step: null,
        standard: 0, read: appearance => appearance.DarkSpaceDimming,
        setting: (appearance, value) => appearance with { DarkSpaceDimming = value });

    /// How wide the strip along the window's edge is that shows a hidden
    /// sidebar when the pointer rests on it, in whole points.
    public static readonly AppearanceNumber SidebarRevealWidth = new(name: "sidebarRevealWidth", minimum: 1, maximum: 24, step: 1,
        standard: 14, read: appearance => appearance.SidebarRevealWidth,
        setting: (appearance, value) => appearance with { SidebarRevealWidth = value });

    /// How long the pointer rests on that strip before the hidden sidebar
    /// shows, in milliseconds; zero shows it at once.
    public static readonly AppearanceNumber SidebarRevealDelay = new(name: "sidebarRevealDelay", minimum: 0, maximum: 1000, step: 10,
        standard: 200, read: appearance => appearance.SidebarRevealDelay,
        setting: (appearance, value) => appearance with { SidebarRevealDelay = value });

    /// How long the sidebar takes to slide out over the page, in
    /// milliseconds, the length every other sidebar slide is measured
    /// against; zero puts it in place at once.
    public static readonly AppearanceNumber SidebarSlideLength = new(name: "sidebarSlideLength", minimum: 0, maximum: 480, step: 10,
        standard: 160, read: appearance => appearance.SidebarSlideLength,
        setting: (appearance, value) => appearance with { SidebarSlideLength = value });

    /// The size tabs, pins and folders are drawn at, as a fraction of their
    /// usual size.
    public static readonly AppearanceNumber TabSize = new(name: "tabSize", minimum: 0.6, maximum: 1.4, step: 0.1, standard: 1,
        read: appearance => appearance.TabSize, setting: (appearance, value) => appearance with { TabSize = value });

    /// The size the Space switcher draws its icons at when it does not fit
    /// them to the sidebar, as a fraction of their usual size.
    public static readonly AppearanceNumber SpaceIconScale = new(name: "spaceIconScale", minimum: 0.3, maximum: 1.5, step: 0.05,
        standard: 1, read: appearance => appearance.SpaceIconScale,
        setting: (appearance, value) => appearance with { SpaceIconScale = value });

    /// How much of the room beside the sidebar a Peek's card takes, from the
    /// share a Quick Window takes of its own room up to all of it.
    public static readonly AppearanceNumber PeekSize = new(name: "peekSize", minimum: 0.8, maximum: 1, step: null, standard: 1,
        read: appearance => appearance.PeekSize, setting: (appearance, value) => appearance with { PeekSize = value });

    /// How long a Peek takes to grow out of its link, in milliseconds, the
    /// length its every motion is measured against; zero puts it in place at
    /// once.
    public static readonly AppearanceNumber PeekOpenLength = new(name: "peekOpenLength", minimum: 0, maximum: 800, step: 10,
        standard: 240, read: appearance => appearance.PeekOpenLength,
        setting: (appearance, value) => appearance with { PeekOpenLength = value });

    /// How opaque the paper under the selected tab and pin is, where the
    /// selected tab style lies on paper: never so clear that its ink text
    /// falls below 4.5:1, even over the darkest sidebar.
    public static readonly AppearanceNumber SelectedTabOpacity = new(name: "selectedTabOpacity", minimum: 0.5, maximum: 1, step: null,
        standard: 0.8, read: appearance => appearance.Tabs.SelectedTabOpacity,
        setting: (appearance, value) => appearance with { Tabs = appearance.Tabs with { SelectedTabOpacity = value } });

    /// How strongly pinned tiles take their color.
    public static readonly AppearanceNumber PinFill = new(name: "pinFill", minimum: 0, maximum: 1, step: null, standard: 0,
        read: appearance => appearance.Tabs.PinFill,
        setting: (appearance, value) => appearance with { Tabs = appearance.Tabs with { PinFill = value } });

    /// How strongly the selected tab glows in its color.
    public static readonly AppearanceNumber PinGlow = new(name: "pinGlow", minimum: 0, maximum: 1, step: null, standard: 0,
        read: appearance => appearance.Tabs.PinGlow,
        setting: (appearance, value) => appearance with { Tabs = appearance.Tabs with { PinGlow = value } });

    /// How far a row the pointer rests on is tinted from neutral toward the
    /// accent.
    public static readonly AppearanceNumber HoverFill = new(name: "hoverFill", minimum: 0, maximum: 1, step: null, standard: 0,
        read: appearance => appearance.Tabs.HoverFill,
        setting: (appearance, value) => appearance with { Tabs = appearance.Tabs with { HoverFill = value } });

    /// How strongly the address field is filled with its color.
    public static readonly AppearanceNumber AddressFill = new(name: "addressFill", minimum: 0, maximum: 1, step: null, standard: 0,
        read: appearance => appearance.Address.Fill,
        setting: (appearance, value) => appearance with { Address = appearance.Address with { Fill = value } });

    /// How strongly the address field's border shows.
    public static readonly AppearanceNumber AddressBorder = new(name: "addressBorder", minimum: 0, maximum: 1, step: null, standard: 0,
        read: appearance => appearance.Address.Border,
        setting: (appearance, value) => appearance with { Address = appearance.Address with { Border = value } });

    public static IReadOnlyList<AppearanceNumber> All { get; } = [
        CornerRadius, WindowBorderWidth, DarkSpaceDimming, SidebarRevealWidth, SidebarRevealDelay, SidebarSlideLength, TabSize,
        SpaceIconScale, PeekSize, PeekOpenLength, SelectedTabOpacity, PinFill, PinGlow, HoverFill, AddressFill, AddressBorder
    ];

    #endregion

    #region Variables

    public string Name { get; }

    /// The least the number may be.
    public double Minimum { get; }

    /// The most the number may be.
    public double Maximum { get; }

    /// The step the number moves in from `Minimum`, or null where it moves
    /// freely.
    public double? Step { get; }

    /// The value a device starts with, and a reset puts back.
    public double Standard { get; }

    private readonly Func<DeviceAppearance, double> read;
    private readonly Func<DeviceAppearance, double, DeviceAppearance> setting;

    #endregion

    #region Constructors

    private AppearanceNumber(string name, double minimum, double maximum, double? step, double standard,
        Func<DeviceAppearance, double> read, Func<DeviceAppearance, double, DeviceAppearance> setting) {
        Name = name;
        Minimum = minimum;
        Maximum = maximum;
        Step = step;
        Standard = standard;
        this.read = read;
        this.setting = setting;
    }

    #endregion

    #region Actions - Lookup

    public static AppearanceNumber? Named(string? name) => All.FirstOrDefault(number => number.Name == name);

    #endregion

    #region Actions - Values

    /// The value `appearance` holds.
    internal double Value(DeviceAppearance appearance) => read(appearance);

    /// `appearance` holding `value`, once it is held to this number's range
    /// and step.
    internal DeviceAppearance Setting(DeviceAppearance appearance, double value) => setting(appearance, Bounded(value));

    /// `appearance` with the value it holds held to this number's range and
    /// step.
    internal DeviceAppearance Bounding(DeviceAppearance appearance) => Setting(appearance, Value(appearance));

    /// `appearance` with this number back at its standard.
    internal DeviceAppearance Restoring(DeviceAppearance appearance) => setting(appearance, Standard);

    /// `value` within the range, on the nearest step from `Minimum`, a half
    /// step rounding up; a value that is not a number takes the standard.
    internal double Bounded(double value) {
        if (!double.IsFinite(value)) return Standard;
        double held = Math.Clamp(value, Minimum, Maximum);
        if (Step is not { } step) return held;
        double snapped = Minimum + (Math.Round((held - Minimum) / step, MidpointRounding.AwayFromZero) * step);
        return Math.Clamp(Math.Round(snapped, SnappedDigits), Minimum, Maximum);
    }

    #endregion
}
