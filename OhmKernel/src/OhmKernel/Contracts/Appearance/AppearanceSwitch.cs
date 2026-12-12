namespace OhmKernel.Contracts;

/// One on-or-off choice of this device's appearance: its standard and where
/// in a `DeviceAppearance` it lives. The standards are the Mac's. Settings
/// name a switch by its `Name`, so a name never changes, and a switch travels
/// as its index in `All`, so `All` is append-only.
public sealed class AppearanceSwitch {
    #region Static Variables

    /// The sidebar stands on the window's right.
    public static readonly AppearanceSwitch SidebarOnRight = new(name: "sidebarOnRight", standard: false,
        isOn: appearance => appearance.SidebarOnRight, setting: (appearance, on) => appearance with { SidebarOnRight = on });

    /// The sidebar's hover strip stays live while a page shows alone in full
    /// screen, so the pointer at the window's edge floats the sidebar over it.
    public static readonly AppearanceSwitch RevealsSidebarInFullScreen = new(name: "revealsSidebarInFullScreen", standard: false,
        isOn: appearance => appearance.RevealsSidebarInFullScreen,
        setting: (appearance, on) => appearance with { RevealsSidebarInFullScreen = on });

    /// A hidden sidebar floats over the page for a moment when a shortcut
    /// moves the window to another Space.
    public static readonly AppearanceSwitch RevealsSidebarOnSpaceShortcut = new(name: "revealsSidebarOnSpaceShortcut", standard: false,
        isOn: appearance => appearance.RevealsSidebarOnSpaceShortcut,
        setting: (appearance, on) => appearance with { RevealsSidebarOnSpaceShortcut = on });

    /// Pages slide when a window switches Spaces; off, they fade.
    public static readonly AppearanceSwitch AnimatesSpacePages = new(name: "animatesSpacePages", standard: true,
        isOn: appearance => appearance.AnimatesSpacePages, setting: (appearance, on) => appearance with { AnimatesSpacePages = on });

    /// A short last row of pins stretches across the sidebar instead of
    /// leaving empty cells.
    public static readonly AppearanceSwitch PinsFillRow = new(name: "pinsFillRow", standard: false,
        isOn: appearance => appearance.PinsFillRow, setting: (appearance, on) => appearance with { PinsFillRow = on });

    /// A picture-in-picture window wears the window border.
    public static readonly AppearanceSwitch ShowsPictureInPictureBorder = new(name: "showsPictureInPictureBorder", standard: true,
        isOn: appearance => appearance.ShowsPictureInPictureBorder,
        setting: (appearance, on) => appearance with { ShowsPictureInPictureBorder = on });

    /// A picture-in-picture window has square corners.
    public static readonly AppearanceSwitch UsesSquarePictureInPictureCorners = new(name: "usesSquarePictureInPictureCorners",
        standard: false, isOn: appearance => appearance.UsesSquarePictureInPictureCorners,
        setting: (appearance, on) => appearance with { UsesSquarePictureInPictureCorners = on });

    /// A narrow window may float its sidebar over the page instead of keeping
    /// the full-screen tab viewer.
    public static readonly AppearanceSwitch AllowsFloatingSidebar = new(name: "allowsFloatingSidebar", standard: false,
        isOn: appearance => appearance.AllowsFloatingSidebar, setting: (appearance, on) => appearance with { AllowsFloatingSidebar = on });

    /// A sidebar tab or pin the pointer rests on shows its preview card.
    public static readonly AppearanceSwitch PreviewsTabsOnHover = new(name: "previewsTabsOnHover", standard: true,
        isOn: appearance => appearance.PreviewsTabsOnHover, setting: (appearance, on) => appearance with { PreviewsTabsOnHover = on });

    /// A sidebar folder the pointer rests on shows a card of its tabs.
    public static readonly AppearanceSwitch PreviewsFoldersOnHover = new(name: "previewsFoldersOnHover", standard: true,
        isOn: appearance => appearance.PreviewsFoldersOnHover,
        setting: (appearance, on) => appearance with { PreviewsFoldersOnHover = on });

    /// Selected tabs wear an outline in their accent.
    public static readonly AppearanceSwitch OutlinesSelectedTabs = new(name: "outlinesSelectedTabs", standard: false,
        isOn: appearance => appearance.Tabs.OutlinesSelectedTabs,
        setting: (appearance, on) => appearance with { Tabs = appearance.Tabs with { OutlinesSelectedTabs = on } });

    /// A selected pin's paper takes the pin's color, under it and washed over
    /// it, rather than staying the white a selected tab is.
    public static readonly AppearanceSwitch TintsSelectedPins = new(name: "tintsSelectedPins", standard: true,
        isOn: appearance => appearance.Tabs.TintsSelectedPins,
        setting: (appearance, on) => appearance with { Tabs = appearance.Tabs with { TintsSelectedPins = on } });

    /// Pins take their website's color.
    public static readonly AppearanceSwitch UsesWebsitePinColor = new(name: "usesWebsitePinColor", standard: true,
        isOn: appearance => appearance.Tabs.UsesWebsitePinColor,
        setting: (appearance, on) => appearance with { Tabs = appearance.Tabs with { UsesWebsitePinColor = on } });

    /// Tabs whose pages are not loaded are dimmed.
    public static readonly AppearanceSwitch DimsUnloadedTabs = new(name: "dimsUnloadedTabs", standard: true,
        isOn: appearance => appearance.Tabs.DimsUnloadedTabs,
        setting: (appearance, on) => appearance with { Tabs = appearance.Tabs with { DimsUnloadedTabs = on } });

    /// A tab playing sound shows bars across it.
    public static readonly AppearanceSwitch ShowsAudioVisualizer = new(name: "showsAudioVisualizer", standard: true,
        isOn: appearance => appearance.Tabs.ShowsAudioVisualizer,
        setting: (appearance, on) => appearance with { Tabs = appearance.Tabs with { ShowsAudioVisualizer = on } });

    /// The address field wears an outline in its accent while it is edited.
    public static readonly AppearanceSwitch UsesAccentWhenEditing = new(name: "usesAccentWhenEditing", standard: false,
        isOn: appearance => appearance.Address.UsesAccentWhenEditing,
        setting: (appearance, on) => appearance with { Address = appearance.Address with { UsesAccentWhenEditing = on } });

    /// The address field grows into the command palette and the palette
    /// shrinks back into it, rather than the palette opening in place.
    public static readonly AppearanceSwitch AnimatesIntoCommandPalette = new(name: "animatesIntoCommandPalette", standard: true,
        isOn: appearance => appearance.Address.AnimatesIntoCommandPalette,
        setting: (appearance, on) => appearance with { Address = appearance.Address with { AnimatesIntoCommandPalette = on } });

    /// The command palette tints its selected row in the Space's accent,
    /// rather than laying it on paper as the sidebar's selected tab is.
    public static readonly AppearanceSwitch TintsPaletteWithSpaceAccent = new(name: "tintsPaletteWithSpaceAccent", standard: false,
        isOn: appearance => appearance.Address.TintsPaletteWithSpaceAccent,
        setting: (appearance, on) => appearance with { Address = appearance.Address with { TintsPaletteWithSpaceAccent = on } });

    /// A live site's address field offers a button that copies its address,
    /// beside Site Controls.
    public static readonly AppearanceSwitch ShowsCopyUrlButton = new(name: "showsCopyUrlButton", standard: false,
        isOn: appearance => appearance.Address.ShowsCopyUrlButton,
        setting: (appearance, on) => appearance with { Address = appearance.Address with { ShowsCopyUrlButton = on } });

    /// Folders keep their highlight when the pointer is elsewhere and none of
    /// their tabs is selected.
    public static readonly AppearanceSwitch FoldersAlwaysVisible = new(name: "foldersAlwaysVisible", standard: false,
        isOn: appearance => appearance.Folders.AlwaysVisible,
        setting: (appearance, on) => appearance with { Folders = appearance.Folders with { AlwaysVisible = on } });

    /// Folder headers show how many tabs they hold.
    public static readonly AppearanceSwitch FoldersShowTabCounts = new(name: "foldersShowTabCounts", standard: true,
        isOn: appearance => appearance.Folders.ShowsTabCounts,
        setting: (appearance, on) => appearance with { Folders = appearance.Folders with { ShowsTabCounts = on } });

    /// Folders draw a border in their color.
    public static readonly AppearanceSwitch FoldersShowBorders = new(name: "foldersShowBorders", standard: true,
        isOn: appearance => appearance.Folders.ShowsBorders,
        setting: (appearance, on) => appearance with { Folders = appearance.Folders with { ShowsBorders = on } });

    /// A folder with a custom icon or emoji shows it in place of the folder
    /// artwork.
    public static readonly AppearanceSwitch FoldersIconOnly = new(name: "foldersIconOnly", standard: false,
        isOn: appearance => appearance.Folders.IconOnly,
        setting: (appearance, on) => appearance with { Folders = appearance.Folders with { IconOnly = on } });

    /// Folder titles take the folder's color.
    public static readonly AppearanceSwitch FoldersTintTitle = new(name: "foldersTintTitle", standard: false,
        isOn: appearance => appearance.Folders.TintsTitle,
        setting: (appearance, on) => appearance with { Folders = appearance.Folders with { TintsTitle = on } });

    /// Groups keep their highlight when the pointer is elsewhere and none of
    /// their tabs is selected.
    public static readonly AppearanceSwitch GroupsAlwaysVisible = new(name: "groupsAlwaysVisible", standard: false,
        isOn: appearance => appearance.Groups.AlwaysVisible,
        setting: (appearance, on) => appearance with { Groups = appearance.Groups with { AlwaysVisible = on } });

    /// Group headers show how many tabs they hold.
    public static readonly AppearanceSwitch GroupsShowTabCounts = new(name: "groupsShowTabCounts", standard: false,
        isOn: appearance => appearance.Groups.ShowsTabCounts,
        setting: (appearance, on) => appearance with { Groups = appearance.Groups with { ShowsTabCounts = on } });

    /// Groups draw a border in their color.
    public static readonly AppearanceSwitch GroupsShowBorders = new(name: "groupsShowBorders", standard: false,
        isOn: appearance => appearance.Groups.ShowsBorders,
        setting: (appearance, on) => appearance with { Groups = appearance.Groups with { ShowsBorders = on } });

    /// Group names take the group's color.
    public static readonly AppearanceSwitch GroupsTintTitle = new(name: "groupsTintTitle", standard: false,
        isOn: appearance => appearance.Groups.TintsTitle,
        setting: (appearance, on) => appearance with { Groups = appearance.Groups with { TintsTitle = on } });

    public static IReadOnlyList<AppearanceSwitch> All { get; } = [
        SidebarOnRight, RevealsSidebarInFullScreen, RevealsSidebarOnSpaceShortcut, AnimatesSpacePages, PinsFillRow,
        ShowsPictureInPictureBorder, UsesSquarePictureInPictureCorners, AllowsFloatingSidebar, PreviewsTabsOnHover,
        PreviewsFoldersOnHover, OutlinesSelectedTabs, TintsSelectedPins, UsesWebsitePinColor, DimsUnloadedTabs, ShowsAudioVisualizer,
        UsesAccentWhenEditing, AnimatesIntoCommandPalette, TintsPaletteWithSpaceAccent, ShowsCopyUrlButton, FoldersAlwaysVisible,
        FoldersShowTabCounts, FoldersShowBorders, FoldersIconOnly, FoldersTintTitle, GroupsAlwaysVisible, GroupsShowTabCounts,
        GroupsShowBorders, GroupsTintTitle
    ];

    #endregion

    #region Variables

    public string Name { get; }

    /// Whether the switch is on for a device that never chose.
    public bool Standard { get; }

    private readonly Func<DeviceAppearance, bool> isOn;
    private readonly Func<DeviceAppearance, bool, DeviceAppearance> setting;

    #endregion

    #region Constructors

    private AppearanceSwitch(string name, bool standard, Func<DeviceAppearance, bool> isOn,
        Func<DeviceAppearance, bool, DeviceAppearance> setting) {
        Name = name;
        Standard = standard;
        this.isOn = isOn;
        this.setting = setting;
    }

    #endregion

    #region Actions - Lookup

    public static AppearanceSwitch? Named(string? name) => All.FirstOrDefault(choice => choice.Name == name);

    #endregion

    #region Actions - Values

    /// Whether `appearance` turns the switch on.
    internal bool IsOn(DeviceAppearance appearance) => isOn(appearance);

    /// `appearance` with the switch turned on or off.
    internal DeviceAppearance Setting(DeviceAppearance appearance, bool on) => setting(appearance, on);

    /// `appearance` with the switch back at its standard.
    internal DeviceAppearance Restoring(DeviceAppearance appearance) => setting(appearance, Standard);

    #endregion
}
