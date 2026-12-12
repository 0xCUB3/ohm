namespace OhmKernel.Contracts;

/// One group of Look and Feel whose Reset puts its choices back, as the Mac's
/// settings groups do: the numbers and switches it holds, and its choices
/// among named options and colors. Resetting every group is the Mac's Reset
/// All, which leaves Peek, picture in picture and the floating sidebar, set
/// elsewhere, as they are. A group travels as its index in `All`, so `All` is
/// append-only.
public sealed class LookAndFeelGroup {
    #region Static Variables

    /// The window's frame, material and side, the accent tabs and the
    /// address field wear, light or dark, and the sidebar's hover strip and
    /// motion.
    public static readonly LookAndFeelGroup Window = new(name: "window",
        numbers: [
            AppearanceNumber.WindowBorderWidth, AppearanceNumber.DarkSpaceDimming, AppearanceNumber.SidebarRevealWidth,
            AppearanceNumber.SidebarRevealDelay, AppearanceNumber.SidebarSlideLength
        ],
        switches: [
            AppearanceSwitch.SidebarOnRight, AppearanceSwitch.AnimatesSpacePages, AppearanceSwitch.RevealsSidebarInFullScreen,
            AppearanceSwitch.RevealsSidebarOnSpaceShortcut
        ],
        choices: (appearance, standard) => AppearanceColor.All.Aggregate(
            appearance with { Mode = standard.Mode, SurfaceMaterial = standard.SurfaceMaterial, SurfaceTone = standard.SurfaceTone },
            (restored, color) => color.Setting(restored, color.Value(standard))));

    /// Where the windows show a page's address.
    public static readonly LookAndFeelGroup AddressBar = new(name: "addressBar", numbers: [], switches: [],
        choices: (appearance, standard) => appearance with { AddressBarPlacement = standard.AddressBarPlacement });

    /// How the Space switcher shows Spaces and sizes their icons.
    public static readonly LookAndFeelGroup SpaceIcons = new(name: "spaceIcons", numbers: [AppearanceNumber.SpaceIconScale],
        switches: [],
        choices: (appearance, standard) =>
            appearance with { SpaceIcons = standard.SpaceIcons, SpaceIconSizing = standard.SpaceIconSizing });

    /// Tabs, pins and the shape and room they share.
    public static readonly LookAndFeelGroup TabsAndPins = new(name: "tabsAndPins",
        numbers: [
            AppearanceNumber.CornerRadius, AppearanceNumber.TabSize, AppearanceNumber.SelectedTabOpacity, AppearanceNumber.PinFill,
            AppearanceNumber.PinGlow, AppearanceNumber.HoverFill
        ],
        switches: [
            AppearanceSwitch.PinsFillRow, AppearanceSwitch.OutlinesSelectedTabs, AppearanceSwitch.TintsSelectedPins,
            AppearanceSwitch.UsesWebsitePinColor, AppearanceSwitch.DimsUnloadedTabs
        ],
        choices: (appearance, standard) => appearance with {
            SidebarSpacing = standard.SidebarSpacing,
            PinLayout = standard.PinLayout,
            Tabs = appearance.Tabs with { Borders = standard.Tabs.Borders, SelectedTabStyle = standard.Tabs.SelectedTabStyle }
        });

    /// How tabs show what their pages are doing.
    public static readonly LookAndFeelGroup TabStatus = new(name: "tabStatus", numbers: [],
        switches: [AppearanceSwitch.ShowsAudioVisualizer],
        choices: (appearance, standard) => appearance with { Tabs = appearance.Tabs with { StatusStyle = standard.Tabs.StatusStyle } });

    /// The address field's fill, border and address, and how it opens the
    /// command palette.
    public static readonly LookAndFeelGroup AddressField = new(name: "addressField",
        numbers: [AppearanceNumber.AddressFill, AppearanceNumber.AddressBorder],
        switches: [
            AppearanceSwitch.UsesAccentWhenEditing, AppearanceSwitch.AnimatesIntoCommandPalette,
            AppearanceSwitch.TintsPaletteWithSpaceAccent, AppearanceSwitch.ShowsCopyUrlButton
        ],
        choices: (appearance, standard) => appearance with { Address = appearance.Address with { Display = standard.Address.Display } });

    public static readonly LookAndFeelGroup Folders = new(name: "folders", numbers: [],
        switches: [
            AppearanceSwitch.FoldersIconOnly, AppearanceSwitch.FoldersTintTitle, AppearanceSwitch.FoldersAlwaysVisible,
            AppearanceSwitch.FoldersShowTabCounts, AppearanceSwitch.FoldersShowBorders
        ],
        choices: (appearance, _) => appearance);

    public static readonly LookAndFeelGroup Groups = new(name: "groups", numbers: [],
        switches: [
            AppearanceSwitch.GroupsTintTitle, AppearanceSwitch.GroupsAlwaysVisible, AppearanceSwitch.GroupsShowTabCounts,
            AppearanceSwitch.GroupsShowBorders
        ],
        choices: (appearance, _) => appearance);

    /// Which sidebar rows show a preview card when the pointer rests on them.
    public static readonly LookAndFeelGroup HoverPreviews = new(name: "hoverPreviews", numbers: [],
        switches: [AppearanceSwitch.PreviewsTabsOnHover, AppearanceSwitch.PreviewsFoldersOnHover],
        choices: (appearance, _) => appearance);

    public static IReadOnlyList<LookAndFeelGroup> All { get; } =
        [Window, AddressBar, SpaceIcons, TabsAndPins, TabStatus, AddressField, Folders, Groups, HoverPreviews];

    #endregion

    #region Variables

    public string Name { get; }

    private readonly IReadOnlyList<AppearanceNumber> numbers;
    private readonly IReadOnlyList<AppearanceSwitch> switches;
    /// The group's choices among named options and colors put back, from
    /// the appearance a device starts with.
    private readonly Func<DeviceAppearance, DeviceAppearance, DeviceAppearance> choices;

    #endregion

    #region Constructors

    private LookAndFeelGroup(string name, IReadOnlyList<AppearanceNumber> numbers, IReadOnlyList<AppearanceSwitch> switches,
        Func<DeviceAppearance, DeviceAppearance, DeviceAppearance> choices) {
        Name = name;
        this.numbers = numbers;
        this.switches = switches;
        this.choices = choices;
    }

    #endregion

    #region Actions - Lookup

    public static LookAndFeelGroup? Named(string? name) => All.FirstOrDefault(group => group.Name == name);

    #endregion

    #region Actions - Reset

    /// `appearance` with every choice of this group back as a device starts
    /// with it, and every other as it was.
    internal DeviceAppearance Restoring(DeviceAppearance appearance) {
        var restored = numbers.Aggregate(appearance, (current, number) => number.Restoring(current));
        restored = switches.Aggregate(restored, (current, choice) => choice.Restoring(current));
        return choices(restored, DeviceAppearance.Default);
    }

    #endregion
}
