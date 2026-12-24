namespace OhmKernel.Contracts;

/// The device class a rule answers for: desktop is the Mac, mobile is iPhone
/// and iPad, and windows is a Windows PC. A platform carries every budget that
/// differs by device, so a rule asks the platform rather than naming one.
/// `All` is append-only, since a platform travels as its index.
public sealed class DevicePlatform {
    #region Static Variables

    /// The Mac gives back a quarter of the eligible pages, at least one, under
    /// warning pressure and every eligible page under critical pressure, and
    /// keeps at most eight tab pages loaded, none off screen past half an
    /// hour. A page on screen is never taken. A manual setup left unfinished starts over at the next
    /// launch, setup asks which look its Spaces wear, and it imports from the
    /// browsers installed on it. First-run setup opens in a window of its own
    /// before any browser window. Agents the person runs on the Mac may use it.
    public static readonly DevicePlatform Desktop = new(name: "desktop", warningReleaseLimit: eligible => Math.Max(1, eligible / 4),
        criticalReleaseLimit: eligible => eligible, keepsSetupDraft: false,
        importsBrowsers: true,
        sharesPagesAcrossWindows: true,
        forcesSetup: environment => environment.ForcesOnboardingWelcome || environment.ForcesDesktopSetup,
        offersAgents: true, filterConditions: [],
        engineConditions: ["env_chromium", "ext_ublock"],
        downloadDestinations: [DownloadDestination.Open, DownloadDestination.RevealInFinder],
        primaryDownloadDestination: DownloadDestination.RevealInFinder,
        supportsBlankWindows: true,
        supportsQuickWindows: true,
        supportsSystemShare: true,
        supportsTaskbarIntegration: false,
        supportsTabSharing: true,
        supportsTabTidying: true,
        supportsMultipleWindows: true,
        supportsSplitView: true,
        offersSplitInSiteControls: true,
        supportsMenuBar: true,
        supportsMenuSelectionActions: false,
        supportsCompactHeaderActions: false,
        supportsDeveloperTools: true,
        supportsDeveloperToolbar: false,
        supportsPageCapture: true,
        supportsHardReload: true,
        supportsMultipleEngines: true,
        supportsHomeScreenShortcuts: false,
        supportsCollapsibleToolbar: false,
        supportsPrivateWindows: true,
        supportsLocalFiles: true,
        supportsElementBlocking: true,
        supportsPdfExport: true,
        supportsWebArchiveExport: true,
        supportsPrinting: true,
        supportsPageQrCode: true,
        supportsExtensionPopupCycling: true,
        supportsExtensionSidePanels: true,
        supportsShortcutCustomization: true,
        supportsCloudSync: true,
        supportsAutofill: true,
        supportsFeatureFlags: true,
        listsSpacesInSettings: true,
        supportsStartingOnNewTab: false,
        supportsQuitConfirmation: true,
        hasCommandKey: true,
        supportsDataPortability: true,
        canRevokePreparedExportOnSpaceLock: true,
        supportsEditingSearchProviders: true,
        publishesSiteControlDocuments: false,
        signInScope: KeptSignInScope,
        listsSystemPermissions: true,
        defaultBrowserRequest: DefaultBrowserRequest.Direct,
        usesOptionKey: true,
        usesTouchGuide: false,
        dragsSplitCards: true,
        setup: new SetupRules(
            holdsFirstWindow: true,
            showsOverWindow: false,
            showcaseOpensStartPage: false,
            supportsManualEntry: true,
            usesInstalledImportFolders: false),
        prompts: new PromptRules(
            refusesStrandedPagePrompts: false,
            answersOnlyThroughWindows: false,
            describesPermissionDismissal: false,
            showsFullPermissionOrigins: false,
            honorsOneTimeDenials: false,
            handlesExternalApplications: false),
        downloads: new DownloadRules(
            byteSizeStyle: ByteSizeStyle.Decimal,
            marking: PromptLabel.MacQuarantine,
            requiresDestinationFilename: false,
            answersDestinationsAcrossSpaces: false,
            requiresOwningWindowToCancelWhenPrompted: false,
            asksWhereToSave: true,
            choosesSpaceFolder: true),
        extensionReviews: new ExtensionReviewRules(
            keepsEnded: false,
            listsAcrossSpaces: false,
            prioritizesWaiting: false,
            protectsEndedReviewSpaces: false),
        updates: new UpdateRules(
            supportsSoftwareUpdates: true,
            supportsReleaseNotes: true,
            resetsChannelWhenRepackaged: false,
            refusesOlderDisplayedVersion: true,
            releasePagePlatform: "mac",
            defaultReleasePageChannel: ReleasePageChannel.Development,
            releasePageChannels: [ReleasePageChannel.Stable, ReleasePageChannel.Nightly, ReleasePageChannel.Development]),
        appearance: new AppearanceRules(
            drawsPreview: true,
            offersDesktopWindowChoices: true,
            drawsTabColorTreatments: true,
            drawsTabStatusStyles: true,
            stylesAddressField: true,
            offersCopyUrlButton: true,
            stylesFoldersAndGroups: true,
            changesAppIcon: true),
        sidebar: new SidebarRules(
            supportsCompactFloating: false,
            supportsWidgets: true,
            usesCoreWidgetPreferences: false,
            revealsOnSpaceShortcut: true,
            drawsSurfaceMaterial: true,
            shapesCorners: true,
            holdsToPreviewTabs: false),
        tabs: new TabRules(
            supportsSeparatePinnedTabClose: true,
            supportsFaviconReturnToSavedUrl: true,
            supportsSplitFocusFollowingPointer: true,
            supportsRecentTabSwitcher: true,
            keepsSplitProportions: true,
            preparesTabDismissal: false,
            managesTabPageResidency: false,
            livePageBudget: TabRules.LivePagesFor(GC.GetGCMemoryInfo().TotalAvailableMemoryBytes),
            idleUnloadAfter: TimeSpan.FromMinutes(30)),
        peek: new PeekRules(
            supportsDraggingLinks: true,
            supportsBackgroundDimming: true,
            supportsSizing: true,
            supportsSample: true),
        palette: new PaletteRules(
            supportsPasteAndGo: true,
            offersQuickWindowOpening: true,
            offersSplitOpening: true),
        pages: new PageRules(
            supportsTranslation: true,
            supportsSpellChecking: true,
            supportsAutomaticPictureInPicture: true,
            usesCustomPictureInPictureWindow: true,
            supportsPerformanceSettings: true,
            startsAtDefaultZoom: true,
            requiresReaderFacts: false,
            tracksOfferedWindowHandoffs: false,
            requiresMainFrameForElementPicker: false,
            opensInspectorNetworkPanel: true,
            supportsFullPageCapture: true,
            supportsFailureCapture: true));

    /// iPhone and iPad give back one page under warning pressure, which the app
    /// also reports as it goes to the background, and every eligible page under
    /// critical pressure, and keep at most four tab pages loaded, none off
    /// screen past ten minutes. Beyond that the system reclaims WebKit's page
    /// processes itself, as it does for every app's pages, and a reclaimed
    /// page comes back through crash recovery when it is shown. An unfinished manual setup
    /// waits for the next launch, since the system may end the app while it is
    /// in the background. Setup asks which look its Spaces wear. First-run
    /// setup covers the browser, which opens beneath it as the person chose. No
    /// agent uses it.
    public static readonly DevicePlatform Mobile = new(name: "mobile", warningReleaseLimit: _ => 1,
        criticalReleaseLimit: eligible => eligible, keepsSetupDraft: true, importsBrowsers: false,
        sharesPagesAcrossWindows: false,
        forcesSetup: environment => environment.ForcesOnboardingWelcome || environment.ForcesMobileSetup,
        offersAgents: false, filterConditions: ["env_mobile"],
        engineConditions: ["env_safari", "ext_ublock"],
        downloadDestinations: [DownloadDestination.QuickLook, DownloadDestination.Share, DownloadDestination.Files],
        primaryDownloadDestination: DownloadDestination.QuickLook,
        supportsBlankWindows: false,
        supportsQuickWindows: true,
        supportsSystemShare: true,
        supportsTaskbarIntegration: false,
        supportsTabSharing: false,
        supportsTabTidying: true,
        supportsMultipleWindows: true,
        supportsSplitView: true,
        offersSplitInSiteControls: false,
        supportsMenuBar: false,
        supportsMenuSelectionActions: false,
        supportsCompactHeaderActions: true,
        supportsDeveloperTools: false,
        supportsDeveloperToolbar: false,
        supportsPageCapture: false,
        supportsHardReload: false,
        supportsMultipleEngines: false,
        supportsHomeScreenShortcuts: true,
        supportsCollapsibleToolbar: true,
        supportsPrivateWindows: true,
        supportsLocalFiles: true,
        supportsElementBlocking: true,
        supportsPdfExport: true,
        supportsWebArchiveExport: true,
        supportsPrinting: true,
        supportsPageQrCode: true,
        supportsExtensionPopupCycling: true,
        supportsExtensionSidePanels: true,
        supportsShortcutCustomization: false,
        supportsCloudSync: true,
        supportsAutofill: true,
        supportsFeatureFlags: false,
        listsSpacesInSettings: false,
        supportsStartingOnNewTab: true,
        supportsQuitConfirmation: false,
        hasCommandKey: true,
        supportsDataPortability: true,
        canRevokePreparedExportOnSpaceLock: true,
        supportsEditingSearchProviders: true,
        publishesSiteControlDocuments: false,
        signInScope: KeptSignInScope,
        listsSystemPermissions: false,
        defaultBrowserRequest: DefaultBrowserRequest.SystemSettings,
        usesOptionKey: true,
        usesTouchGuide: true,
        dragsSplitCards: false,
        setup: new SetupRules(
            holdsFirstWindow: false,
            showsOverWindow: false,
            showcaseOpensStartPage: true,
            supportsManualEntry: false,
            usesInstalledImportFolders: false),
        prompts: new PromptRules(
            refusesStrandedPagePrompts: false,
            answersOnlyThroughWindows: false,
            describesPermissionDismissal: false,
            showsFullPermissionOrigins: false,
            honorsOneTimeDenials: false,
            handlesExternalApplications: false),
        downloads: new DownloadRules(
            byteSizeStyle: ByteSizeStyle.Decimal,
            marking: null,
            requiresDestinationFilename: false,
            answersDestinationsAcrossSpaces: false,
            requiresOwningWindowToCancelWhenPrompted: false,
            asksWhereToSave: false,
            choosesSpaceFolder: true),
        extensionReviews: new ExtensionReviewRules(
            keepsEnded: false,
            listsAcrossSpaces: false,
            prioritizesWaiting: false,
            protectsEndedReviewSpaces: false),
        updates: new UpdateRules(
            supportsSoftwareUpdates: false,
            supportsReleaseNotes: true,
            resetsChannelWhenRepackaged: false,
            refusesOlderDisplayedVersion: false,
            releasePagePlatform: "ios",
            defaultReleasePageChannel: ReleasePageChannel.TestFlight,
            releasePageChannels: [ReleasePageChannel.AppStore, ReleasePageChannel.TestFlight]),
        appearance: new AppearanceRules(
            drawsPreview: true,
            offersDesktopWindowChoices: false,
            drawsTabColorTreatments: true,
            drawsTabStatusStyles: true,
            stylesAddressField: true,
            offersCopyUrlButton: false,
            stylesFoldersAndGroups: true,
            changesAppIcon: true),
        sidebar: new SidebarRules(
            supportsCompactFloating: true,
            supportsWidgets: true,
            usesCoreWidgetPreferences: false,
            revealsOnSpaceShortcut: false,
            drawsSurfaceMaterial: true,
            shapesCorners: true,
            holdsToPreviewTabs: true),
        tabs: new TabRules(
            supportsSeparatePinnedTabClose: true,
            supportsFaviconReturnToSavedUrl: false,
            supportsSplitFocusFollowingPointer: false,
            supportsRecentTabSwitcher: false,
            keepsSplitProportions: true,
            preparesTabDismissal: false,
            managesTabPageResidency: false,
            livePageBudget: 4,
            idleUnloadAfter: TimeSpan.FromMinutes(10)),
        peek: new PeekRules(
            supportsDraggingLinks: false,
            supportsBackgroundDimming: false,
            supportsSizing: false,
            supportsSample: false),
        palette: new PaletteRules(
            supportsPasteAndGo: false,
            offersQuickWindowOpening: false,
            offersSplitOpening: false),
        pages: new PageRules(
            supportsTranslation: true,
            supportsSpellChecking: false,
            supportsAutomaticPictureInPicture: false,
            usesCustomPictureInPictureWindow: false,
            supportsPerformanceSettings: false,
            startsAtDefaultZoom: true,
            requiresReaderFacts: false,
            tracksOfferedWindowHandoffs: false,
            requiresMainFrameForElementPicker: false,
            opensInspectorNetworkPanel: false,
            supportsFullPageCapture: false,
            supportsFailureCapture: false));

    /// A Windows PC runs Ohm's Chromium as the Mac does, so it gives back
    /// pages under pressure as the Mac does and its windows share one set of
    /// pages. First-run setup opens before any browser window, as on the Mac.
    /// Setup doesn't offer to import other browsers yet, since reading their
    /// profiles is the Mac's alone so far, and no agent uses it.
    public static readonly DevicePlatform Windows = new(name: "windows", warningReleaseLimit: _ => 1,
        criticalReleaseLimit: eligible => Math.Max(1, (eligible + 1) / 2), keepsSetupDraft: false,
        importsBrowsers: true,
        sharesPagesAcrossWindows: true,
        forcesSetup: environment => environment.ForcesOnboardingWelcome || environment.ForcesDesktopSetup,
        offersAgents: false, filterConditions: [],
        engineConditions: ["env_chromium", "ext_ublock"],
        downloadDestinations: [DownloadDestination.Open, DownloadDestination.RevealInExplorer, DownloadDestination.Share],
        primaryDownloadDestination: DownloadDestination.Open,
        supportsBlankWindows: true,
        supportsQuickWindows: true,
        supportsSystemShare: true,
        supportsTaskbarIntegration: true,
        supportsTabSharing: true,
        supportsTabTidying: false,
        supportsMultipleWindows: true,
        supportsSplitView: true,
        offersSplitInSiteControls: true,
        supportsMenuBar: false,
        supportsMenuSelectionActions: true,
        supportsCompactHeaderActions: false,
        supportsDeveloperTools: true,
        supportsDeveloperToolbar: true,
        supportsPageCapture: true,
        supportsHardReload: true,
        supportsMultipleEngines: false,
        supportsHomeScreenShortcuts: false,
        supportsCollapsibleToolbar: false,
        supportsPrivateWindows: true,
        supportsLocalFiles: true,
        supportsElementBlocking: true,
        supportsPdfExport: true,
        supportsWebArchiveExport: true,
        supportsPrinting: true,
        supportsPageQrCode: true,
        supportsExtensionPopupCycling: true,
        supportsExtensionSidePanels: true,
        supportsShortcutCustomization: true,
        supportsCloudSync: false,
        supportsAutofill: false,
        supportsFeatureFlags: true,
        listsSpacesInSettings: true,
        supportsStartingOnNewTab: false,
        supportsQuitConfirmation: true,
        hasCommandKey: false,
        supportsDataPortability: true,
        canRevokePreparedExportOnSpaceLock: false,
        supportsEditingSearchProviders: true,
        publishesSiteControlDocuments: true,
        signInScope: _ => PromptLabel.SignInScope,
        listsSystemPermissions: false,
        defaultBrowserRequest: DefaultBrowserRequest.SystemSettings,
        usesOptionKey: false,
        usesTouchGuide: false,
        dragsSplitCards: false,
        setup: new SetupRules(
            holdsFirstWindow: true,
            showsOverWindow: true,
            showcaseOpensStartPage: false,
            supportsManualEntry: true,
            usesInstalledImportFolders: true),
        prompts: new PromptRules(
            refusesStrandedPagePrompts: true,
            answersOnlyThroughWindows: true,
            describesPermissionDismissal: true,
            showsFullPermissionOrigins: true,
            honorsOneTimeDenials: true,
            handlesExternalApplications: true),
        downloads: new DownloadRules(
            byteSizeStyle: ByteSizeStyle.Binary,
            marking: PromptLabel.WindowsMarking,
            requiresDestinationFilename: true,
            answersDestinationsAcrossSpaces: true,
            requiresOwningWindowToCancelWhenPrompted: true,
            asksWhereToSave: true,
            choosesSpaceFolder: true),
        extensionReviews: new ExtensionReviewRules(
            keepsEnded: true,
            listsAcrossSpaces: true,
            prioritizesWaiting: true,
            protectsEndedReviewSpaces: true),
        updates: new UpdateRules(
            supportsSoftwareUpdates: true,
            supportsReleaseNotes: true,
            resetsChannelWhenRepackaged: true,
            refusesOlderDisplayedVersion: true,
            releasePagePlatform: "windows",
            defaultReleasePageChannel: ReleasePageChannel.Development,
            releasePageChannels: [ReleasePageChannel.Development]),
        appearance: new AppearanceRules(
            drawsPreview: true,
            offersDesktopWindowChoices: true,
            drawsTabColorTreatments: true,
            drawsTabStatusStyles: true,
            stylesAddressField: true,
            offersCopyUrlButton: true,
            stylesFoldersAndGroups: true,
            changesAppIcon: false),
        sidebar: new SidebarRules(
            supportsCompactFloating: false,
            supportsWidgets: true,
            usesCoreWidgetPreferences: true,
            revealsOnSpaceShortcut: true,
            drawsSurfaceMaterial: true,
            shapesCorners: false,
            holdsToPreviewTabs: false),
        tabs: new TabRules(
            supportsSeparatePinnedTabClose: true,
            supportsFaviconReturnToSavedUrl: true,
            supportsSplitFocusFollowingPointer: true,
            supportsRecentTabSwitcher: true,
            keepsSplitProportions: true,
            preparesTabDismissal: true,
            managesTabPageResidency: true),
        peek: new PeekRules(
            supportsDraggingLinks: true,
            supportsBackgroundDimming: true,
            supportsSizing: true,
            supportsSample: true),
        palette: new PaletteRules(
            supportsPasteAndGo: true,
            offersQuickWindowOpening: true,
            offersSplitOpening: true,
            offersTabOpeningWithoutSource: true,
            offersExpandedAppearanceSettings: true),
        pages: new PageRules(
            supportsTranslation: false,
            supportsSpellChecking: true,
            supportsAutomaticPictureInPicture: true,
            usesCustomPictureInPictureWindow: false,
            supportsPerformanceSettings: false,
            startsAtDefaultZoom: true,
            requiresReaderFacts: true,
            tracksOfferedWindowHandoffs: true,
            requiresMainFrameForElementPicker: true,
            opensInspectorNetworkPanel: true,
            supportsFullPageCapture: true,
            supportsFailureCapture: true),
        verifiesSpaceProtection: true);

    public static IReadOnlyList<DevicePlatform> All { get; } = [Desktop, Mobile, Windows];

    #endregion

    #region Variables

    public string Name { get; }

    /// Whether the device store keeps an unfinished manual setup for the next
    /// launch.
    public bool KeepsSetupDraft { get; }

    /// Whether setup offers to import from other browsers installed here.
    /// Where it does not, setup goes from the welcome to setting up Spaces by
    /// hand.
    public bool ImportsBrowsers { get; }

    /// Whether the windows over one workspace share one set of pages, as the
    /// Mac's do; each iPad scene keeps pages of its own. The core's own rule,
    /// which no platform reads.
    internal bool SharesPagesAcrossWindows { get; }

    /// Whether the UI rechecks a Site Controls action against the published document.
    internal bool PublishesSiteControlDocuments { get; }

    /// Whether agents the person runs on the device, such as coding agents,
    /// may use Ohm. The core's own rule, which no platform reads.
    internal bool OffersAgents { get; }

    /// Whether Ohm's Ask and Device Link reach the device: the Mac runs Ask
    /// and hosts, and an iPhone or iPad asks a Mac it is paired with. The
    /// core's own rule, which no platform reads.
    internal bool OffersAsk => this == Desktop || this == Mobile;

    /// The `!#if` tokens that hold on this platform in the filter lists the
    /// core prepares, beside its engine's own. The core's own rule, which no
    /// platform reads.
    internal IReadOnlyList<string> FilterConditions { get; }

    /// The `!#if` tokens that hold for the filter the core checks requests and
    /// documents against: Chromium's where Chromium checks each request
    /// itself, WebKit's on iPhone and iPad. The core's own rule.
    internal IReadOnlyList<string> EngineConditions { get; }

    /// The destinations a finished download's menu offers on this platform, in order.
    public IReadOnlyList<DownloadDestination> DownloadDestinations { get; }

    /// Where clicking a finished download's row goes on this platform.
    public DownloadDestination PrimaryDownloadDestination { get; }

    /// Whether the platform opens temporary blank windows.
    public bool SupportsBlankWindows { get; }

    /// Whether the platform opens floating Quick Windows.
    public bool SupportsQuickWindows { get; }

    /// Whether the platform offers the system share sheet for pages.
    public bool SupportsSystemShare { get; }

    /// Whether the shell integrates with the Windows taskbar and caption.
    public bool SupportsTaskbarIntegration { get; }

    /// Whether the platform offers live tab sharing.
    public bool SupportsTabSharing { get; }

    /// Whether the platform offers on-device tab tidying.
    public bool SupportsTabTidying { get; }

    /// Whether the platform opens more than one browser window at a time.
    public bool SupportsMultipleWindows { get; }

    /// Whether the platform offers side-by-side Split View controls.
    public bool SupportsSplitView { get; }

    /// Whether Site Controls offer Split With Next Tab.
    public bool OffersSplitInSiteControls { get; }

    /// Whether the platform has an application menu bar.
    public bool SupportsMenuBar { get; }

    /// Whether context menus include explicit sidebar multi-selection actions.
    public bool SupportsMenuSelectionActions { get; }

    /// Whether the Space header menu carries compact actions such as New
    /// Window, Close Private Tabs, and Settings.
    public bool SupportsCompactHeaderActions { get; }

    /// Whether the platform offers web inspector and developer-mode controls.
    public bool SupportsDeveloperTools { get; }

    /// Whether the platform offers the responsive-viewport developer toolbar.
    public bool SupportsDeveloperToolbar { get; }

    /// Whether the platform offers viewport region capture controls.
    public bool SupportsPageCapture { get; }

    /// Whether Site Controls offer Reload (Ignore Cache).
    public bool SupportsHardReload { get; }

    /// Whether the platform can host pages on more than one browsing engine.
    public bool SupportsMultipleEngines { get; }

    /// Whether the platform offers Add to Home Screen for web pages.
    public bool SupportsHomeScreenShortcuts { get; }

    /// Whether the platform offers a collapsible compact page toolbar.
    public bool SupportsCollapsibleToolbar { get; }

    /// Whether the platform opens private browsing windows.
    public bool SupportsPrivateWindows { get; }

    /// Whether the platform opens local files in tabs through a file picker.
    public bool SupportsLocalFiles { get; }

    /// Whether the platform offers an interactive element-blocking picker on pages.
    public bool SupportsElementBlocking { get; }

    /// Whether the platform exports pages as PDF documents.
    public bool SupportsPdfExport { get; }

    /// Whether the platform saves pages as Web Archives.
    public bool SupportsWebArchiveExport { get; }

    /// Whether the platform opens a print sheet for pages.
    public bool SupportsPrinting { get; }

    /// Whether the platform shows a QR code for the active page's address.
    public bool SupportsPageQrCode { get; }

    /// Whether the platform cycles through toolbar extension popups.
    public bool SupportsExtensionPopupCycling { get; }

    /// Whether the platform hosts extension side panels in a window.
    public bool SupportsExtensionSidePanels { get; }

    /// Whether a person can rebind keyboard shortcuts on the platform, in Settings.
    public bool SupportsShortcutCustomization { get; }

    /// Whether the platform syncs browsing data through iCloud.
    public bool SupportsCloudSync { get; }

    /// Whether the platform offers Ohm's passwords, passkeys, addresses, and
    /// payment cards autofill.
    public bool SupportsAutofill { get; }

    /// Whether the platform hosts an engine feature-flags settings page.
    public bool SupportsFeatureFlags { get; }

    /// Whether Settings lists each Space in its sidebar between the leading
    /// and trailing destination groups and opens a Space on tabbed pages,
    /// rather than listing Spaces and Extensions as rows in one destination list.
    public bool ListsSpacesInSettings { get; }

    /// Whether a person chooses between a launch opening on a new tab in the
    /// default Space and on the Start Page, which is a phone's tab viewer,
    /// rather than between the Start Page and the tab that was active when
    /// Ohm last quit. The core's own rule, which no platform reads.
    internal bool SupportsStartingOnNewTab { get; }

    /// Whether quitting from the keyboard or the Quit menu item can ask first.
    /// The core's own rule, which no platform reads.
    internal bool SupportsQuitConfirmation { get; }

    /// Whether the keyboard's modifier keys are Command and Option, which
    /// Settings writes with their symbols, as the Mac's and an iPad's
    /// keyboards have them; elsewhere they are Ctrl and Alt. The core's own
    /// rule, which no platform reads.
    internal bool HasCommandKey { get; }

    /// Whether Advanced Settings offers importing and exporting browser data
    /// and exporting bookmarks. The core's own rule, which no platform reads.
    internal bool SupportsDataPortability { get; }

    /// Whether the save flow can revoke a prepared export if a Space locks before the file is saved.
    internal bool CanRevokePreparedExportOnSpaceLock { get; }

    /// Whether Settings lists every search provider, each opened to its
    /// shortcuts and options and edited, with the ways to add one and to
    /// restore the built-ins. The core's own rule, which no platform reads.
    internal bool SupportsEditingSearchProviders { get; }

    /// Whether the Privacy page lists what the operating system lets Ohm
    /// reach, each with the way to ask for it or open the system's settings,
    /// as the Mac's does (OhmMac's BrowserSystemPrivacySettingsPane.swift:11).
    /// iPhone and iPad show a Space's privacy there instead
    /// (BrowserSettingsDestinationRouter.swift:94-99), and Windows never drew
    /// such rows (PrivacyPane.svelte:20-33). The core's own rule, which no
    /// platform reads.
    internal bool ListsSystemPermissions { get; }

    /// How Ohm asks to become the default browser here: the Mac asks the
    /// system directly (OhmMac's BrowserPlatformDefaultBrowserSystem.swift:6),
    /// iPhone and iPad open the system's Settings (OhmMobile's
    /// BrowserPlatformDefaultBrowserSystem.swift:12), and so does Windows,
    /// whose Default apps only the person may change (shell-transport.ts's
    /// `openDefaultApps`). The core's own rule, which no platform reads.
    internal DefaultBrowserRequest DefaultBrowserRequest { get; }

    /// Whether the platform's modifier key for Clear All is Option rather than
    /// Alt, so the Getting Started Clear lesson names Option on Apple platforms
    /// and Alt on Windows. The Mac names Option in
    /// `OhmShared/Features/GettingStarted/BrowserGettingStartedState.swift:120`
    /// and holds Option in
    /// `OhmShared/Features/Sidebar/Components/BrowserSidebarTabList/Components/BrowserCurrentTabsDivider.swift:5,45`;
    /// iPhone and iPad hardware keyboards carry Option (`DevicePlatform.cs:162`);
    /// Windows names Alt in `OhmDesktop/ui/app/src/guide/guide.ts:77` and holds
    /// Alt in `OhmDesktop/ui/app/src/shell/Sidebar/CurrentTabsDivider.svelte:25`.
    public bool UsesOptionKey { get; }

    /// Whether Getting Started presents its touch lessons and touch buttons
    /// rather than the pointer guide. The Mac presents the pointer guide in
    /// `OhmMac/Features/GettingStarted/BrowserGettingStartedView.swift:139-140`
    /// (`BrowserGettingStartedPracticeWindow.swift:14`, `supportsTouch: false`);
    /// iPhone and iPad present the touch guide in
    /// `OhmMobile/Features/GettingStarted/BrowserMobileGettingStartedView.swift:90,105-106`;
    /// Windows presents the pointer guide in
    /// `OhmDesktop/ui/app/src/guide/GettingStartedView.svelte:201-202`.
    public bool UsesTouchGuide { get; }

    /// Whether holding Shift+Command lets a person drag Split View cards to
    /// rearrange them, which the Split View practice card describes only where
    /// the platform implements it. The Mac installs its pointer monitor in
    /// `OhmMac/Features/SplitView/Components/BrowserSplitCardPointerMonitor.swift:4`
    /// and mentions it in
    /// `OhmMac/Features/GettingStarted/BrowserGettingStartedPracticeWindow.swift:144`;
    /// iPhone and iPad do not ship that monitor (`OhmMac/` only); Windows only
    /// drags column dividers (`OhmDesktop/ui/app/src/shell/PageColumns.svelte:239`)
    /// and omits the card-drag sentence (`OhmDesktop/ui/app/src/guide/PracticeWindow.svelte:163`).
    public bool DragsSplitCards { get; }

    /// How first-run setup, the showcase and manual setup open.
    internal SetupRules Setup { get; }

    /// How a platform owns page prompts and handles site permission requests.
    internal PromptRules Prompts { get; }

    /// How a platform presents, saves and answers for downloads.
    internal DownloadRules Downloads { get; }

    /// How windows list, order and retain extension reviews.
    internal ExtensionReviewRules ExtensionReviews { get; }

    /// Whether a platform offers updates and release notes, and which releases it accepts.
    internal UpdateRules Updates { get; }

    /// Which controls the platform offers for the look of Ohm.
    internal AppearanceRules Appearance { get; }

    /// How the sidebar appears and what it can show.
    internal SidebarRules Sidebar { get; }

    /// Which tab actions and split view behaviors the platform supports.
    internal TabRules Tabs { get; }

    /// How the platform opens, sizes and previews Peek.
    internal PeekRules Peek { get; }

    /// What the command palette accepts and where it opens addresses.
    internal PaletteRules Palette { get; }

    /// Which page settings and behaviors the platform supports.
    internal PageRules Pages { get; }

    /// Whether the host verifies the owner before it can protect a Space.
    internal bool VerifiesSpaceProtection { get; }

    /// The most pages pressure at each level may take back, from the number of
    /// eligible pages.
    private readonly IReadOnlyDictionary<MemoryPressureLevel, Func<int, int>> releaseLimits;

    /// Whether a launch environment forces first-run setup on this platform,
    /// whatever the device completed.
    private readonly Func<LaunchEnvironment, bool> forcesSetup;

    /// What a sign-in question says about whose sign-in it is, over a
    /// connection that is secure or not: on the Mac, iPhone and iPad, which
    /// keep sign-ins, whether Ohm may save it; on Windows, which keeps
    /// none, only its Space. The core's own rule, which no platform reads.
    private readonly Func<bool, PromptLabel> signInScope;

    #endregion

    #region Constructors

    private DevicePlatform(string name, Func<int, int> warningReleaseLimit, Func<int, int> criticalReleaseLimit,
        bool keepsSetupDraft, bool importsBrowsers, bool sharesPagesAcrossWindows,
        Func<LaunchEnvironment, bool> forcesSetup, bool offersAgents,
        IReadOnlyList<string> filterConditions, IReadOnlyList<string> engineConditions,
        IReadOnlyList<DownloadDestination> downloadDestinations, DownloadDestination primaryDownloadDestination,
        bool supportsBlankWindows, bool supportsQuickWindows, bool supportsSystemShare, bool supportsTaskbarIntegration,
        bool supportsTabSharing,
        bool supportsTabTidying, bool supportsMultipleWindows, bool supportsSplitView, bool offersSplitInSiteControls,
        bool supportsMenuBar, bool supportsMenuSelectionActions, bool supportsCompactHeaderActions, bool supportsDeveloperTools,
        bool supportsDeveloperToolbar, bool supportsPageCapture, bool supportsHardReload, bool supportsMultipleEngines,
        bool supportsHomeScreenShortcuts, bool supportsCollapsibleToolbar, bool supportsPrivateWindows, bool supportsLocalFiles,
        bool supportsElementBlocking, bool supportsPdfExport, bool supportsWebArchiveExport, bool supportsPrinting,
        bool supportsPageQrCode, bool supportsExtensionPopupCycling, bool supportsExtensionSidePanels,
        bool supportsShortcutCustomization, bool supportsCloudSync, bool supportsAutofill, bool supportsFeatureFlags,
        bool listsSpacesInSettings, bool supportsStartingOnNewTab,
        bool supportsQuitConfirmation,
        bool hasCommandKey,
        bool supportsDataPortability, bool canRevokePreparedExportOnSpaceLock, bool supportsEditingSearchProviders,
        bool publishesSiteControlDocuments,
        Func<bool, PromptLabel> signInScope,
        bool listsSystemPermissions,
        DefaultBrowserRequest defaultBrowserRequest,
        bool usesOptionKey, bool usesTouchGuide, bool dragsSplitCards,
        SetupRules setup,
        PromptRules prompts,
        DownloadRules downloads,
        ExtensionReviewRules extensionReviews,
        UpdateRules updates,
        AppearanceRules appearance,
        SidebarRules sidebar,
        TabRules tabs,
        PeekRules peek,
        PaletteRules palette,
        PageRules pages, bool verifiesSpaceProtection = false) {
        Name = name;
        VerifiesSpaceProtection = verifiesSpaceProtection;
        PublishesSiteControlDocuments = publishesSiteControlDocuments;
        KeepsSetupDraft = keepsSetupDraft;
        ImportsBrowsers = importsBrowsers;
        SharesPagesAcrossWindows = sharesPagesAcrossWindows;
        OffersAgents = offersAgents;
        FilterConditions = filterConditions;
        EngineConditions = engineConditions;
        DownloadDestinations = downloadDestinations;
        PrimaryDownloadDestination = primaryDownloadDestination;
        SupportsBlankWindows = supportsBlankWindows;
        SupportsQuickWindows = supportsQuickWindows;
        SupportsSystemShare = supportsSystemShare;
        SupportsTaskbarIntegration = supportsTaskbarIntegration;
        SupportsTabSharing = supportsTabSharing;
        SupportsTabTidying = supportsTabTidying;
        SupportsMultipleWindows = supportsMultipleWindows;
        SupportsSplitView = supportsSplitView;
        OffersSplitInSiteControls = offersSplitInSiteControls;
        SupportsMenuBar = supportsMenuBar;
        SupportsMenuSelectionActions = supportsMenuSelectionActions;
        SupportsCompactHeaderActions = supportsCompactHeaderActions;
        SupportsDeveloperTools = supportsDeveloperTools;
        SupportsDeveloperToolbar = supportsDeveloperToolbar;
        SupportsPageCapture = supportsPageCapture;
        SupportsHardReload = supportsHardReload;
        SupportsMultipleEngines = supportsMultipleEngines;
        SupportsHomeScreenShortcuts = supportsHomeScreenShortcuts;
        SupportsCollapsibleToolbar = supportsCollapsibleToolbar;
        SupportsPrivateWindows = supportsPrivateWindows;
        SupportsLocalFiles = supportsLocalFiles;
        SupportsElementBlocking = supportsElementBlocking;
        SupportsPdfExport = supportsPdfExport;
        SupportsWebArchiveExport = supportsWebArchiveExport;
        SupportsPrinting = supportsPrinting;
        SupportsPageQrCode = supportsPageQrCode;
        SupportsExtensionPopupCycling = supportsExtensionPopupCycling;
        SupportsExtensionSidePanels = supportsExtensionSidePanels;
        SupportsShortcutCustomization = supportsShortcutCustomization;
        SupportsCloudSync = supportsCloudSync;
        SupportsAutofill = supportsAutofill;
        SupportsFeatureFlags = supportsFeatureFlags;
        ListsSpacesInSettings = listsSpacesInSettings;
        SupportsStartingOnNewTab = supportsStartingOnNewTab;
        SupportsQuitConfirmation = supportsQuitConfirmation;
        HasCommandKey = hasCommandKey;
        SupportsDataPortability = supportsDataPortability;
        CanRevokePreparedExportOnSpaceLock = canRevokePreparedExportOnSpaceLock;
        SupportsEditingSearchProviders = supportsEditingSearchProviders;
        this.forcesSetup = forcesSetup;
        releaseLimits = new Dictionary<MemoryPressureLevel, Func<int, int>> {
            [MemoryPressureLevel.Warning] = warningReleaseLimit,
            [MemoryPressureLevel.Critical] = criticalReleaseLimit
        };
        this.signInScope = signInScope;
        ListsSystemPermissions = listsSystemPermissions;
        DefaultBrowserRequest = defaultBrowserRequest;
        UsesOptionKey = usesOptionKey;
        UsesTouchGuide = usesTouchGuide;
        DragsSplitCards = dragsSplitCards;
        Setup = setup;
        Prompts = prompts;
        Downloads = downloads;
        ExtensionReviews = extensionReviews;
        Updates = updates;
        Appearance = appearance;
        Sidebar = sidebar;
        Tabs = tabs;
        Peek = peek;
        Palette = palette;
        Pages = pages;
    }

    #endregion

    #region Actions - Lookup

    public static DevicePlatform? Named(string? name) => All.FirstOrDefault(platform => platform.Name == name);

    #endregion

    #region Actions - Prompts

    /// What a sign-in over a `secure` connection or not says about whose
    /// sign-in it is.
    internal PromptLabel SignInScope(bool secure) => signInScope(secure);

    /// Whose sign-in it is where Ohm keeps sign-ins, as the Mac's
    /// `BrowserDialogPresenter.authenticationMessage` says it: Ohm saves one
    /// only from a secure connection.
    private static PromptLabel KeptSignInScope(bool secure) => secure ? PromptLabel.SignInKept : PromptLabel.SignInNotKept;

    #endregion

    #region Actions - Setup

    /// Whether `environment` forces first-run setup on this platform, whatever
    /// the device completed.
    internal bool ForcesSetup(LaunchEnvironment environment) {
        ArgumentNullException.ThrowIfNull(environment);
        return forcesSetup(environment);
    }

    #endregion

    #region Actions - Memory pressure

    /// How many of `eligiblePageCount` pages pressure at `level` may take back.
    public int ReleaseLimit(MemoryPressureLevel level, int eligiblePageCount) => releaseLimits[level](eligiblePageCount);

    #endregion
}
