namespace OhmKernel.Contracts;

/// Which controls the platform offers for the look of Ohm.
internal sealed class AppearanceRules {
    #region Variables

    /// Whether Appearance draws a preview of the window its choices change,
    /// where Settings has no live sidebar beside it to show them. The Mac pins
    /// one beside the form in BrowserLookAndFeelSettingsPane.swift:33, and
    /// iPhone and iPad show the same shared pane, and Windows draws one above
    /// Appearance's choices with its live sidebar's own styles
    /// (LookAndFeelPreviewSurface.svelte). The core's own rule, which no
    /// platform reads.
    internal bool DrawsPreview { get; }

    /// Whether Appearance offers the window choices only the desktop has:
    /// light or dark, dimming Space colors in dark, and the hidden sidebar's
    /// hover area, delay, slide time and full-screen hover. The Mac adds them
    /// in OhmMac's BrowserPlatformAppearanceSettingsSection.swift:37-52;
    /// iPhone and iPad add only Space page motion in OhmMobile's
    /// BrowserPlatformAppearanceSettingsSection.swift:14-17. Windows reads
    /// each in WindowAppearance.svelte.ts:32-45 and SidebarSlot.svelte:259,
    /// 283 and 664. The core's own rule, which no platform reads.
    internal bool OffersDesktopWindowChoices { get; }

    /// Whether tabs and pins wear the color treatments the person chooses:
    /// borders, the selected tab's outline, pinned fill, the selected tab's
    /// glow and the hover tint, as on the Mac and iPhone and iPad
    /// (BrowserTabAppearanceGroup.swift:76-136), and on Windows, whose window
    /// wears them as SidebarTreatments.ts gives them. The core's own rule,
    /// which no platform reads.
    internal bool DrawsTabColorTreatments { get; }

    /// Whether the person chooses how tabs show what their pages are doing,
    /// as a badge or in place of the icon, and whether sound shows bars, as
    /// on the Mac and iPhone and iPad (BrowserTabStatusAppearanceGroup.swift:
    /// 18-33), and on Windows, whose tabs wear their sound's badge and bars
    /// (TabStatus.ts). The core's own rule, which no platform reads.
    internal bool DrawsTabStatusStyles { get; }

    /// Whether the person styles the address field, its fill, border, how
    /// much of the address it shows and its outline while edited, and the
    /// palette's selected row in the Space's accent, as on the Mac and iPhone
    /// and iPad (BrowserAddressAppearanceGroup.swift:29-68), and on Windows,
    /// whose address field and palette wear them as SidebarTreatments.ts
    /// gives them. The core's own rule, which no platform reads.
    internal bool StylesAddressField { get; }

    /// Whether the desktop address field can offer a button that copies its address.
    internal bool OffersCopyUrlButton { get; }

    /// Whether the person chooses how folders and groups read: icon-only
    /// folders, tinted titles, highlights, tab counts and borders, as on the
    /// Mac and iPhone and iPad (BrowserFolderAppearanceGroup.swift:28-60,
    /// BrowserGroupAppearanceGroup.swift:18-43), and on Windows, whose
    /// folders and groups wear them as SidebarTreatments.ts gives them. The
    /// core's own rule, which no platform reads.
    internal bool StylesFoldersAndGroups { get; }

    /// Whether the person chooses the app's icon from Ohm's and the houses',
    /// as the Mac does for the Dock (OhmMac's
    /// BrowserPlatformAppIconSettingsSection.swift:13-27) and iPhone and iPad
    /// for the Home Screen (OhmMobile's BrowserPlatformAppIconSettingsSection
    /// .swift). Windows has no icon to change. The core's own rule, which no
    /// platform reads.
    internal bool ChangesAppIcon { get; }

    #endregion

    #region Constructors

    /// Sets the rules for one platform.
    internal AppearanceRules(
        bool drawsPreview,
        bool offersDesktopWindowChoices,
        bool drawsTabColorTreatments,
        bool drawsTabStatusStyles,
        bool stylesAddressField,
        bool offersCopyUrlButton,
        bool stylesFoldersAndGroups,
        bool changesAppIcon) {
        DrawsPreview = drawsPreview;
        OffersDesktopWindowChoices = offersDesktopWindowChoices;
        DrawsTabColorTreatments = drawsTabColorTreatments;
        DrawsTabStatusStyles = drawsTabStatusStyles;
        StylesAddressField = stylesAddressField;
        OffersCopyUrlButton = offersCopyUrlButton;
        StylesFoldersAndGroups = stylesFoldersAndGroups;
        ChangesAppIcon = changesAppIcon;
    }

    #endregion
}
