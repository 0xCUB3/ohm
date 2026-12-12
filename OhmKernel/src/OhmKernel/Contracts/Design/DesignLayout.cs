namespace OhmKernel.Contracts;

/// Cross-feature layout geometry shared by desktop chrome. `All` is
/// append-only.
public sealed class DesignLayout {
    #region Static Variables

    public const int SidebarMinimumRowHeight = 24;
    public const int SidebarPinHeight = 47;
    public const int SidebarMinimumPinHeight = 32;
    public const int SidebarPointerTarget = 28;
    public const int SidebarFaviconSize = 18;
    public const int SidebarFaviconMinimumRadius = 2;
    public const double SidebarFaviconRadiusRatio = 0.2;
    public const int SidebarLiftTileSize = 52;
    public const int SidebarLiftCardWidth = 240;
    public const int SidebarLiftCardHeight = 160;

    /// Height of the determinate progress line across a page waiting for paint.
    public const int PageLoadingProgressHeight = 2;

    /// Standard one-point divider or hairline stroke width.
    public static readonly DesignLayout Hairline = new(name: "hairline", points: 1);

    /// Focus ring stroke width around keyboard-focused controls.
    public static readonly DesignLayout FocusRing = new(name: "focusRing", points: 3);

    /// Accent border width around a pinned tab tile.
    public static readonly DesignLayout PinnedAccentBorderWidth = new(name: "pinnedAccentBorderWidth", points: 2);

    /// Standard desktop sidebar row height (Mac and Windows).
    public static readonly DesignLayout SidebarRowHeight = new(name: "sidebarRowHeight", points: 40);

    /// Standard width of a hover preview beside a sidebar row.
    public static readonly DesignLayout TabPreviewWidth = new(name: "tabPreviewWidth", points: 280);

    /// Width of the desktop Site Controls popover before it meets the window edges.
    public static readonly DesignLayout SiteControlsWidth = new(name: "siteControlsWidth", points: 320);

    /// The height of an actionable row in the desktop menu presenter.
    public static readonly DesignLayout MenuRowHeight = new(name: "menuRowHeight", points: 28);

    /// The height of the address field.
    public static readonly DesignLayout AddressFieldHeight = new(name: "addressFieldHeight", points: 36);

    /// The address field's horizontal inset.
    public static readonly DesignLayout AddressFieldInset = new(name: "addressFieldInset", points: 9);

    /// The spacing between the address field's controls.
    public static readonly DesignLayout AddressFieldGap = new(name: "addressFieldGap", points: 7);

    /// The width of the outline while editing the address.
    public static readonly DesignLayout AddressEditingStroke = new(name: "addressEditingStroke", points: 0.5);

    /// The corner radius of the command palette.
    public static readonly DesignLayout PaletteRadius = new(name: "paletteRadius", points: 26);

    /// The preferred width of the command palette.
    public static readonly DesignLayout PaletteWidth = new(name: "paletteWidth", points: 720);

    /// The maximum height of the palette result list.
    public static readonly DesignLayout PaletteResultHeight = new(name: "paletteResultHeight", points: 390);

    /// The height of the palette's address and search field.
    public static readonly DesignLayout PaletteFieldHeight = new(name: "paletteFieldHeight", points: 68);

    /// The height of a palette result row.
    public static readonly DesignLayout PaletteRowHeight = new(name: "paletteRowHeight", points: 54);

    /// The spacing between palette result rows.
    public static readonly DesignLayout PaletteRowGap = new(name: "paletteRowGap", points: 6);

    /// The size of the plate behind a palette result icon.
    public static readonly DesignLayout PaletteIconPlate = new(name: "paletteIconPlate", points: 34);

    /// The inset around the palette results.
    public static readonly DesignLayout PaletteResultInset = new(name: "paletteResultInset", points: 14);

    /// The height of the strip holding palette section chips.
    public static readonly DesignLayout PaletteChipStrip = new(name: "paletteChipStrip", points: 44);

    /// The preferred width of the palette when it fits beside the address.
    public static readonly DesignLayout PaletteInlineWidth = new(name: "paletteInlineWidth", points: 440);

    /// Width of the Settings sidebar when Settings is a tab.
    public static readonly DesignLayout SettingsSidebarWidth = new(name: "settingsSidebarWidth", points: 224);

    /// Width of the grouped form column inside Settings.
    public static readonly DesignLayout SettingsFormWidth = new(name: "settingsFormWidth", points: 640);

    /// Minimum inset on either side of the Settings form.
    public static readonly DesignLayout SettingsFormInset = new(name: "settingsFormInset", points: 12);

    /// Height of the compact Settings page identity.
    public static readonly DesignLayout SettingsHeaderHeight = new(name: "settingsHeaderHeight", points: 52);

    /// Size of the app icon in the Settings build summary.
    public static readonly DesignLayout SettingsBuildIcon = new(name: "settingsBuildIcon", points: 40);

    /// Height of the inline Look and Feel window crop.
    public static readonly DesignLayout SettingsPreviewHeight = new(name: "settingsPreviewHeight", points: 300);

    /// Least page width beside the sidebar in the Look and Feel crop.
    public static readonly DesignLayout SettingsPreviewPageMinimum = new(name: "settingsPreviewPageMinimum", points: 72);

    /// Natural width of the desktop sidebar.
    public static readonly DesignLayout SidebarIdealWidth = new(name: "sidebarIdealWidth", points: 289);

    /// Minimum Mac Setup window width and the desktop breakpoint for showing its preview.
    public static readonly DesignLayout SetupRoomMinimumWidth = new(name: "setupRoomMinimumWidth", points: 1120);

    /// Minimum width of the Setup panel beside the preview.
    public static readonly DesignLayout SetupPanelMinimumWidth = new(name: "setupPanelMinimumWidth", points: 380);

    /// Maximum width of the Setup panel beside the preview.
    public static readonly DesignLayout SetupPanelMaximumWidth = new(name: "setupPanelMaximumWidth", points: 440);

    /// Paper room inset surrounding the Setup preview.
    public static readonly DesignLayout SetupPreviewInset = new(name: "setupPreviewInset", points: 44);

    /// Size of the mark on the Setup welcome sheet.
    public static readonly DesignLayout SetupWelcomeMark = new(name: "setupWelcomeMark", points: 76);

    /// Height of a recent tab's page picture.
    public static readonly DesignLayout RecentTabThumbnailHeight = new(name: "recentTabThumbnailHeight", points: 112);

    /// Width of a recent tab's page picture in a single-page card.
    public static readonly DesignLayout RecentTabSingleWidth = new(name: "recentTabSingleWidth", points: 176);

    /// Width of each page picture in a recent split-tab card.
    public static readonly DesignLayout RecentTabSplitWidth = new(name: "recentTabSplitWidth", points: 136);

    /// Height reserved for a recent tab's favicon and title.
    public static readonly DesignLayout RecentTabTitleHeight = new(name: "recentTabTitleHeight", points: 24);

    /// Thickness of the selection ring around a recent tab card.
    public static readonly DesignLayout RecentTabRing = new(name: "recentTabRing", points: 2);

    /// Size of the symbol plate at the head of a page failure.
    public static readonly DesignLayout FailurePlate = new(name: "failurePlate", points: 72);

    /// Gap between the sections of a page failure.
    public static readonly DesignLayout FailureGap = new(name: "failureGap", points: 26);

    /// Maximum reading width of a page failure.
    public static readonly DesignLayout FailureWidth = new(name: "failureWidth", points: 660);

    /// Horizontal padding of the Mac's regular page failure.
    public static readonly DesignLayout FailureInset = new(name: "failureInset", points: 48);

    /// Interior padding of the suggestions and technical details cards.
    public static readonly DesignLayout FailureCardInset = new(name: "failureCardInset", points: 18);

    /// Maximum reading width of the session recovery content.
    public static readonly DesignLayout SessionRecoveryWidth = new(name: "sessionRecoveryWidth", points: 500);

    /// Maximum width of the destination title in a Quick Window's toolbar.
    public static readonly DesignLayout QuickDestinationTitleWidth = new(name: "quickDestinationTitleWidth", points: 118);

    /// Width of the destination picker in a Quick Window's toolbar.
    public static readonly DesignLayout QuickDestinationMenuWidth = new(name: "quickDestinationMenuWidth", points: 30);

    /// Padding before the Quick Window's destination identity.
    public static readonly DesignLayout QuickDestinationInset = new(name: "quickDestinationInset", points: 10);

    /// The sidebar's back, forward and reload hit target in the pointer shell.
    public static readonly DesignLayout SidebarNavigationTarget = new(name: "sidebarNavigationTarget", points: 30);

    /// The diameter of the material disc on the sidebar's jump button.
    public static readonly DesignLayout SidebarScrollBubble = new(name: "sidebarScrollBubble", points: 22);

    /// Minimum height of the window notice capsule.
    public static readonly DesignLayout FeedbackCapsuleHeight = new(name: "feedbackCapsuleHeight", points: 40);

    /// Maximum width of the window notice capsule.
    public static readonly DesignLayout FeedbackCapsuleWidth = new(name: "feedbackCapsuleWidth", points: 520);

    /// Inset of the window notice from the window edges.
    public static readonly DesignLayout FeedbackInset = new(name: "feedbackInset", points: 18);

    /// Horizontal padding of the window notice and engine info bar.
    public static readonly DesignLayout FeedbackInlinePadding = new(name: "feedbackInlinePadding", points: 14);

    /// Maximum width of a page info bar.
    public static readonly DesignLayout InfoBarWidth = new(name: "infoBarWidth", points: 640);

    /// Vertical padding of a page info bar.
    public static readonly DesignLayout InfoBarBlockPadding = new(name: "infoBarBlockPadding", points: 10);

    /// Size of the info bar minimize control.
    public static readonly DesignLayout InfoBarControlSize = new(name: "infoBarControlSize", points: 24);

    /// Width of the pointer find bar query field.
    public static readonly DesignLayout FindFieldWidth = new(name: "findFieldWidth", points: 190);

    /// Minimum width of the pointer find bar match count.
    public static readonly DesignLayout FindStatusWidth = new(name: "findStatusWidth", points: 62);

    /// Height of the pointer find bar.
    public static readonly DesignLayout FindBarHeight = new(name: "findBarHeight", points: 36);

    /// Horizontal inset of the pointer find bar.
    public static readonly DesignLayout FindBarInset = new(name: "findBarInset", points: 10);

    /// Maximum width of a page link destination preview.
    public static readonly DesignLayout LinkStatusWidth = new(name: "linkStatusWidth", points: 560);

    /// Corner radius of the link destination preview.
    public static readonly DesignLayout LinkStatusRadius = new(name: "linkStatusRadius", points: 10);

    /// Width of the document tile that flies into Downloads.
    public static readonly DesignLayout DownloadFlightWidth = new(name: "downloadFlightWidth", points: 42);

    /// Height of the document tile that flies into Downloads.
    public static readonly DesignLayout DownloadFlightHeight = new(name: "downloadFlightHeight", points: 46);

    /// Diameter of a utility fan destination.
    public static readonly DesignLayout UtilityFanButton = new(name: "utilityFanButton", points: 44);

    /// Distance between utility fan destinations.
    public static readonly DesignLayout UtilityFanSpace = new(name: "utilityFanSpace", points: 64);

    /// Distance from the trigger edge to the utility fan.
    public static readonly DesignLayout UtilityFanOffset = new(name: "utilityFanOffset", points: 30);

    /// Stroke of the aggregate progress around the Common Lists button.
    public static readonly DesignLayout DownloadControlStroke = new(name: "downloadControlStroke", points: 2.5);

    /// Item spacing of the pointer find bar.
    public static readonly DesignLayout FindBarGap = new(name: "findBarGap", points: 6);

    /// The height of a control in the Peek action bar.
    public static readonly DesignLayout PeekControlHeight = new(name: "peekControlHeight", points: 48);

    /// The width of the destination control in the Peek action bar.
    public static readonly DesignLayout PeekDestinationWidth = new(name: "peekDestinationWidth", points: 206);

    /// The space between the Peek card and its controls.
    public static readonly DesignLayout PeekControlGap = new(name: "peekControlGap", points: 10);

    /// The rounding of the floating Peek page.
    public static readonly DesignLayout PeekCardRadius = new(name: "peekCardRadius", points: 15);

    /// Height of the Mac's compact Site Controls action tile.
    public static readonly DesignLayout SiteControlsActionHeight = new(name: "siteControlsActionHeight", points: 46);

    /// Height of a row in the Mac's Site Controls popover.
    public static readonly DesignLayout SiteControlsRowHeight = new(name: "siteControlsRowHeight", points: 32);

    /// Height of the Mac's Site Controls Space chip.
    public static readonly DesignLayout SiteControlsChipHeight = new(name: "siteControlsChipHeight", points: 24);

    /// Size of Now Playing artwork on desktop.
    public static readonly DesignLayout SidebarWidgetArtwork = new(name: "sidebarWidgetArtwork", points: 50);

    /// Size of the application's badge in the software update card.
    public static readonly DesignLayout SidebarWidgetBadge = new(name: "sidebarWidgetBadge", points: 30);

    /// Size of the controlling tab's favicon.
    public static readonly DesignLayout SidebarWidgetFavicon = new(name: "sidebarWidgetFavicon", points: 22);

    /// Diameter of the centered transport button.
    public static readonly DesignLayout SidebarWidgetPlayback = new(name: "sidebarWidgetPlayback", points: 32);

    /// Quiet button diameter and stepper hit width.
    public static readonly DesignLayout SidebarWidgetControl = new(name: "sidebarWidgetControl", points: 24);

    /// Depth exposed beneath the front card.
    public static readonly DesignLayout SidebarWidgetPeek = new(name: "sidebarWidgetPeek", points: 6);

    /// Diameter of a deck stepper dot.
    public static readonly DesignLayout SidebarWidgetDot = new(name: "sidebarWidgetDot", points: 5);

    /// Distance a drag must travel to flip the card.
    public static readonly DesignLayout SidebarWidgetDragThreshold = new(name: "sidebarWidgetDragThreshold", points: 40);

    /// Initial width of an extension side panel, as BrowserSplitPanelLayoutMetrics uses.
    public static readonly DesignLayout SidePanelWidth = new(name: "sidePanelWidth", points: 360);

    /// Lower width bound for resizing an extension side panel.
    public static readonly DesignLayout SidePanelMinimum = new(name: "sidePanelMinimum", points: 280);

    /// Upper width bound for resizing an extension side panel.
    public static readonly DesignLayout SidePanelMaximum = new(name: "sidePanelMaximum", points: 600);

    /// Height of the header in BrowserExtensionSidePanelCard.
    public static readonly DesignLayout SidePanelHeader = new(name: "sidePanelHeader", points: 32);

    /// Every layout token, in wire tag order.
    public static IReadOnlyList<DesignLayout> All { get; } = [
        Hairline, FocusRing, PinnedAccentBorderWidth, SidebarRowHeight, TabPreviewWidth, SiteControlsWidth, MenuRowHeight,
        AddressFieldHeight, AddressFieldInset, AddressFieldGap, AddressEditingStroke, PaletteRadius, PaletteWidth,
        PaletteResultHeight, PaletteFieldHeight, PaletteRowHeight, PaletteRowGap, PaletteIconPlate, PaletteResultInset,
        PaletteChipStrip, PaletteInlineWidth, SettingsSidebarWidth, SettingsFormWidth, SettingsFormInset,
        SettingsHeaderHeight, SettingsBuildIcon, SettingsPreviewHeight, SettingsPreviewPageMinimum, SidebarIdealWidth,
        SetupRoomMinimumWidth, SetupPanelMinimumWidth, SetupPanelMaximumWidth, SetupPreviewInset, SetupWelcomeMark,
        RecentTabThumbnailHeight, RecentTabSingleWidth, RecentTabSplitWidth, RecentTabTitleHeight, RecentTabRing,
        FailurePlate, FailureGap, FailureWidth, FailureInset, FailureCardInset, SessionRecoveryWidth,
        QuickDestinationTitleWidth, QuickDestinationMenuWidth, QuickDestinationInset, SidebarNavigationTarget,
        SidebarScrollBubble, FeedbackCapsuleHeight, FeedbackCapsuleWidth, FeedbackInset, FeedbackInlinePadding,
        InfoBarWidth, InfoBarBlockPadding, InfoBarControlSize, FindFieldWidth, FindStatusWidth, FindBarHeight,
        FindBarInset, LinkStatusWidth, LinkStatusRadius, DownloadFlightWidth, DownloadFlightHeight, UtilityFanButton,
        UtilityFanSpace, UtilityFanOffset, DownloadControlStroke, FindBarGap,
        PeekControlHeight, PeekDestinationWidth, PeekControlGap, PeekCardRadius, SiteControlsActionHeight,
        SiteControlsRowHeight, SiteControlsChipHeight, SidebarWidgetArtwork, SidebarWidgetBadge, SidebarWidgetFavicon,
        SidebarWidgetPlayback, SidebarWidgetControl, SidebarWidgetPeek, SidebarWidgetDot, SidebarWidgetDragThreshold,
        SidePanelWidth, SidePanelMinimum, SidePanelMaximum, SidePanelHeader
    ];

    #endregion

    #region Variables

    /// The token's stable name.
    public string Name { get; }

    /// The layout measure, in points (CSS pixels on the desktop interface).
    public double Points { get; }

    #endregion

    #region Constructors

    private DesignLayout(string name, double points) {
        Name = name;
        Points = points;
    }

    #endregion

    #region Actions - Lookup

    /// The layout token named `name`, or null if none matches.
    public static DesignLayout? Named(string? name) => All.FirstOrDefault(layout => layout.Name == name);

    #endregion
}
