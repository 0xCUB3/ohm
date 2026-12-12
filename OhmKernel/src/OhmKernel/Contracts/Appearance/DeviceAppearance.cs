namespace OhmKernel.Contracts;

/// How Ohm looks on this device, on every Space and window: every choice
/// the Mac's `BrowserDeviceAppearanceStore` keeps, with the three window
/// choices the Mac kept apart (Space page motion, the sidebar over a page in
/// full screen and after a Space shortcut). The device store keeps it and
/// never syncs it.
///
/// Every number is held to the range and step its `AppearanceNumber` gives
/// whenever a value arrives, so a published appearance never holds one out of
/// range. Durations are in milliseconds, sizes in points, and the rest are
/// fractions of their full value. `SpaceIcons` stays null until the person
/// chooses how the Space switcher shows Spaces.
public sealed record DeviceAppearance(AppearanceMode Mode, SurfaceMaterial SurfaceMaterial, SurfaceTone SurfaceTone,
    double DarkSpaceDimming, double WindowBorderWidth, bool SidebarOnRight, AddressBarPlacement AddressBarPlacement,
    double SidebarRevealWidth, double SidebarRevealDelay, double SidebarSlideLength, bool RevealsSidebarInFullScreen,
    bool RevealsSidebarOnSpaceShortcut, bool AnimatesSpacePages, double CornerRadius, double TabSize, SidebarSpacing SidebarSpacing,
    PinLayout PinLayout, bool PinsFillRow, SpaceIconDisplay? SpaceIcons, SpaceIconSizing SpaceIconSizing, double SpaceIconScale,
    double PeekSize, double PeekOpenLength, bool ShowsPictureInPictureBorder, bool UsesSquarePictureInPictureCorners,
    bool AllowsFloatingSidebar, bool PreviewsTabsOnHover, bool PreviewsFoldersOnHover, TabAppearance Tabs, AddressAppearance Address,
    FolderAppearance Folders, GroupAppearance Groups) {
    #region Static Variables

    private const double ContentScaleResponse = 0.5;
    private const double BasePinSpacing = 8;
    private const double MinimumPinSpacing = 2;

    /// The appearance of a device whose person never chose one.
    public static DeviceAppearance Default { get; } = new(AppearanceMode.System, SurfaceMaterial.Regular, SurfaceTone.Automatic,
        AppearanceNumber.DarkSpaceDimming.Standard, AppearanceNumber.WindowBorderWidth.Standard, AppearanceSwitch.SidebarOnRight.Standard,
        AddressBarPlacement.Sidebar, AppearanceNumber.SidebarRevealWidth.Standard, AppearanceNumber.SidebarRevealDelay.Standard,
        AppearanceNumber.SidebarSlideLength.Standard, AppearanceSwitch.RevealsSidebarInFullScreen.Standard,
        AppearanceSwitch.RevealsSidebarOnSpaceShortcut.Standard, AppearanceSwitch.AnimatesSpacePages.Standard,
        AppearanceNumber.CornerRadius.Standard, AppearanceNumber.TabSize.Standard, SidebarSpacing.Standard, PinLayout.Balanced,
        AppearanceSwitch.PinsFillRow.Standard, SpaceIcons: null, SpaceIconSizing.Automatic, AppearanceNumber.SpaceIconScale.Standard,
        AppearanceNumber.PeekSize.Standard, AppearanceNumber.PeekOpenLength.Standard, AppearanceSwitch.ShowsPictureInPictureBorder.Standard,
        AppearanceSwitch.UsesSquarePictureInPictureCorners.Standard, AppearanceSwitch.AllowsFloatingSidebar.Standard,
        AppearanceSwitch.PreviewsTabsOnHover.Standard, AppearanceSwitch.PreviewsFoldersOnHover.Standard,
        new TabAppearance(TabBorderScope.Selected, AppearanceSwitch.OutlinesSelectedTabs.Standard, SelectedTabStyle.White,
            AppearanceNumber.SelectedTabOpacity.Standard, AppearanceSwitch.TintsSelectedPins.Standard,
            AppearanceSwitch.UsesWebsitePinColor.Standard, AppearanceSwitch.DimsUnloadedTabs.Standard, AppearanceNumber.PinFill.Standard,
            AppearanceNumber.PinGlow.Standard, AppearanceNumber.HoverFill.Standard, Color: null, TabStatusStyle.Badge,
            AppearanceSwitch.ShowsAudioVisualizer.Standard),
        new AddressAppearance(AppearanceNumber.AddressFill.Standard, AppearanceNumber.AddressBorder.Standard,
            AppearanceSwitch.UsesAccentWhenEditing.Standard, AppearanceSwitch.AnimatesIntoCommandPalette.Standard,
            AppearanceSwitch.TintsPaletteWithSpaceAccent.Standard, AppearanceSwitch.ShowsCopyUrlButton.Standard, AddressDisplay.TwoLines,
            Color: null),
        new FolderAppearance(AppearanceSwitch.FoldersAlwaysVisible.Standard, AppearanceSwitch.FoldersShowTabCounts.Standard,
            AppearanceSwitch.FoldersShowBorders.Standard, AppearanceSwitch.FoldersIconOnly.Standard,
            AppearanceSwitch.FoldersTintTitle.Standard),
        new GroupAppearance(AppearanceSwitch.GroupsAlwaysVisible.Standard, AppearanceSwitch.GroupsShowTabCounts.Standard,
            AppearanceSwitch.GroupsShowBorders.Standard, AppearanceSwitch.GroupsTintTitle.Standard));

    #endregion

    #region Variables

    /// Whether pages run to the window's edges, with no border around them.
    [Resolved]
    public bool IsBorderless => WindowBorderWidth == 0;

    /// How the Space switcher shows Spaces: as the person chose, or as icons
    /// until they choose.
    [Resolved]
    public SpaceIconDisplay ShownSpaceIcons => SpaceIcons ?? SpaceIconDisplay.Icons;

    /// The factor tab titles and icons take, moving half as far from 1 as
    /// `TabSize`, as the Mac's `BrowserSidebarDensity.contentScale`.
    [Resolved]
    public double TabContentScale => 1 + ((TabSize - 1) * ContentScaleResponse);

    /// The gap between pinned tiles, in points, never so narrow that two tiles
    /// touch, as the Mac's `BrowserSidebarDensity.pinSpacing`.
    [Resolved]
    public double PinSpacing => Math.Max(MinimumPinSpacing, BasePinSpacing * TabSize * SidebarSpacing.Factor);

    /// Whether a window that draws dark dims each Space's colors, as the Mac's
    /// `dimsSpaceColors` does in a dark window: whenever the dimming is above none.
    [Resolved]
    public bool DimsSpaceColorsInDark => DarkSpaceDimming > 0;

    #endregion

    #region Actions - Rules

    /// This appearance with every number held to its range and step, and
    /// each color to the channels a color has: a number that is not one
    /// takes its standard, and a color that is not one is cleared.
    internal DeviceAppearance Bounded() {
        var bounded = AppearanceNumber.All.Aggregate(this, (appearance, number) => number.Bounding(appearance));
        return AppearanceColor.All.Aggregate(bounded, (appearance, color) => color.Bounding(appearance));
    }

    #endregion
}
