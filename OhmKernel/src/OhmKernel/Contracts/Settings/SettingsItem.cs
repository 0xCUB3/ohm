namespace OhmKernel.Contracts;

/// One row of a Settings page, as the Mac draws it: its title and subtitle,
/// spelled as the Mac spells them, and the accessibility identifier the Mac's
/// control ships with, where it has one. A row is known by its item alone.
/// An item travels as its index in `All`, so `All` is append-only.
public sealed class SettingsItem {
    #region Static Variables

    // General

    /// Whether Ohm is the default browser, and the way to make it so.
    public static readonly SettingsItem DefaultBrowser = new(name: "defaultBrowser", title: "Default browser");

    /// What a new window shows first.
    public static readonly SettingsItem StartupBehavior = new(name: "startupBehavior", title: "When Ohm opens");

    /// Whether a launch opens on a new tab rather than the Start Page.
    public static readonly SettingsItem StartsOnNewTab = new(name: "startsOnNewTab", title: "Start on new tab",
        accessibilityIdentifier: "start-on-new-tab");

    /// The Space a launch opens.
    public static readonly SettingsItem DefaultSpace = new(name: "defaultSpace", title: "Default Space",
        accessibilityIdentifier: "default-space-picker");

    /// Whether a narrow window may float its sidebar over the page.
    public static readonly SettingsItem AllowsFloatingSidebar = new(name: "allowsFloatingSidebar", title: "Allow floating sidebar",
        accessibilityIdentifier: "allow-floating-sidebar");

    public static readonly SettingsItem OffersTranslation = new(name: "offersTranslation", title: "Offer to translate pages");

    public static readonly SettingsItem AutomaticallyTranslates = new(name: "automaticallyTranslates",
        title: "Translate automatically", accessibilityIdentifier: "automatic-translation-toggle");

    /// The downloaded languages a page translates from without being asked,
    /// each with the language it translates into.
    public static readonly SettingsItem TranslationLanguages = new(name: "translationLanguages",
        title: "Translate automatically from");

    public static readonly SettingsItem ChecksSpelling = new(name: "checksSpelling", title: "Check spelling",
        accessibilityIdentifier: "continuous-spell-checking-toggle");

    /// A picture-in-picture window as the switches below it draw one.
    public static readonly SettingsItem PictureInPicturePreview = new(name: "pictureInPicturePreview",
        title: "Picture in Picture preview");

    public static readonly SettingsItem ShowsPictureInPictureBorder = new(name: "showsPictureInPictureBorder", title: "Show border",
        accessibilityIdentifier: "picture-in-picture-window-border");

    public static readonly SettingsItem UsesSquarePictureInPictureCorners = new(name: "usesSquarePictureInPictureCorners",
        title: "Square corners", accessibilityIdentifier: "picture-in-picture-square-corners");

    public static readonly SettingsItem AutomaticallyEntersPictureInPicture = new(name: "automaticallyEntersPictureInPicture",
        title: "When switching tabs", accessibilityIdentifier: "automatic-picture-in-picture-toggle");

    public static readonly SettingsItem FloatsVideoOnAppSwitch = new(name: "floatsVideoOnAppSwitch", title: "When switching apps");

    public static readonly SettingsItem FloatsVideoOnDesktopSwitch = new(name: "floatsVideoOnDesktopSwitch",
        title: "When leaving Ohm’s desktop");

    public static readonly SettingsItem FloatsMutedVideo = new(name: "floatsMutedVideo", title: "Float muted videos",
        accessibilityIdentifier: "picture-in-picture-muted-video");

    public static readonly SettingsItem RedocksVideoOnFocus = new(name: "redocksVideoOnFocus",
        title: "Return video when its tab regains focus");

    public static readonly SettingsItem AutomaticallyShowsDeveloperToolbar = new(name: "automaticallyShowsDeveloperToolbar",
        title: "Developer toolbar on local pages", accessibilityIdentifier: "automatic-developer-toolbar-toggle");

    public static readonly SettingsItem ConfirmsQuit = new(name: "confirmsQuit", title: "Ask before quitting",
        accessibilityIdentifier: "ask-before-quitting");

    // Tabs

    public static readonly SettingsItem FocusesNewTabs = new(name: "focusesNewTabs", title: "Switch to tabs opened from links",
        subtitle: "Hold Shift as you open a link to do the opposite.",
        accessibilityIdentifier: "focus-new-tabs-opened-from-links-toggle");

    public static readonly SettingsItem FollowsMovedTabs = new(name: "followsMovedTabs", title: "Follow tabs moved to another Space",
        accessibilityIdentifier: "follow-tabs-moved-to-another-space-toggle");

    public static readonly SettingsItem NewTabPosition = new(name: "newTabPosition", title: "Open new tabs at",
        accessibilityIdentifier: "new-tab-position");

    public static readonly SettingsItem NewTabsJoinFolder = new(name: "newTabsJoinFolder", title: "Open new tabs in the current folder",
        accessibilityIdentifier: "new-tabs-join-folder-toggle");

    public static readonly SettingsItem PinnedTabClose = new(name: "pinnedTabClose", title: "Pinned tabs after closing",
        accessibilityIdentifier: "pinned-tab-close-policy");

    public static readonly SettingsItem SavedTabClose = new(name: "savedTabClose", title: "Saved tabs after closing",
        accessibilityIdentifier: "saved-tab-close-policy");

    public static readonly SettingsItem UnloadedSavedTabsStay = new(name: "unloadedSavedTabsStay", title: "Keep saved tabs after unloading",
        accessibilityIdentifier: "saved-tab-unload-keeps-tab");

    public static readonly SettingsItem SavedTabFaviconReturnsToSavedUrl = new(name: "savedTabFaviconReturnsToSavedUrl",
        title: "Click the favicon to return to the saved URL", accessibilityIdentifier: "saved-tab-favicon-root-return");

    public static readonly SettingsItem SplitFocusFollowsMouse = new(name: "splitFocusFollowsMouse", title: "Focus follows pointer");

    public static readonly SettingsItem ShowsRecentTabs = new(name: "showsRecentTabs", title: "Show recent tabs while switching");

    /// Whether the sidebar offers Tidy, and what Tidy needs to run here.
    public static readonly SettingsItem TabTidying = new(name: "tabTidying", title: "Offer Tidy for open tabs",
        accessibilityIdentifier: "offer-tab-tidying-toggle");

    /// The sidebar widgets a person turns on or off.
    public static readonly SettingsItem SidebarWidgets = new(name: "sidebarWidgets", title: "Sidebar widgets");

    // Links

    /// Where a link from another app opens when no route takes it.
    public static readonly SettingsItem ExternalLinkDestination = new(name: "externalLinkDestination", title: "Open in",
        accessibilityIdentifier: "external-link-destination");

    /// The Space a link from another app opens in, for a destination that asks for one.
    public static readonly SettingsItem ExternalLinkSpace = new(name: "externalLinkSpace", title: "Space");

    public static readonly SettingsItem QuickWindowArchivePolicy = new(name: "quickWindowArchivePolicy", title: "Auto-archive");

    public static readonly SettingsItem RemembersSpaceBySite = new(name: "remembersSpaceBySite",
        title: "Remember the chosen Space for each site");

    public static readonly SettingsItem OpensPeekAutomatically = new(name: "opensPeekAutomatically",
        title: "Open cross-site links from pinned and saved tabs in Peek", accessibilityIdentifier: "automatic-peek");

    public static readonly SettingsItem PeekModifier = new(name: "peekModifier", title: "Open Peek with",
        accessibilityIdentifier: "peek-click-modifier");

    public static readonly SettingsItem DragsLinksToPeek = new(name: "dragsLinksToPeek", title: "Drag links to Peek",
        accessibilityIdentifier: "drag-links-to-peek-toggle");

    public static readonly SettingsItem DimsPageBehindPeek = new(name: "dimsPageBehindPeek", title: "Dim the page behind Peek",
        accessibilityIdentifier: "dim-page-behind-peek-toggle");

    public static readonly SettingsItem PeekSize = new(name: "peekSize", title: "Peek size", accessibilityIdentifier: "peek-size");

    public static readonly SettingsItem PeekOpenLength = new(name: "peekOpenLength", title: "Peek animation time",
        accessibilityIdentifier: "peek-animation-time");

    /// A sample Peek floated over Settings, so a person can try the Peek they chose.
    public static readonly SettingsItem TestPeek = new(name: "testPeek", title: "Test Peek", accessibilityIdentifier: "test-peek");

    /// The routes that send matching links from other apps to a Space, in the order they are tried.
    public static readonly SettingsItem LinkRoutes = new(name: "linkRoutes", title: "Routing");

    // About

    /// The running app's icon, name, version and build.
    public static readonly SettingsItem AppIdentity = new(name: "appIdentity", title: "Ohm");

    /// Software update checks, channel and status.
    public static readonly SettingsItem SoftwareUpdates = new(name: "softwareUpdates", title: "Software updates");

    /// The link to this build's release notes on Ohm's site.
    public static readonly SettingsItem ReleaseNotes = new(name: "releaseNotes", title: "What's New",
        accessibilityIdentifier: "about-whats-new-link");

    /// The link to the project's GitHub Discussions, where feedback goes.
    public static readonly SettingsItem ShareFeedback = new(name: "shareFeedback", title: "Share Feedback",
        accessibilityIdentifier: "about-feedback-link");

    /// The link to Ohm's issue tracker.
    public static readonly SettingsItem ReportIssue = new(name: "reportIssue", title: "Report an Issue",
        accessibilityIdentifier: "about-issues-link");

    /// The link to Ohm's public roadmap.
    public static readonly SettingsItem ViewRoadmap = new(name: "viewRoadmap", title: "View the Roadmap",
        accessibilityIdentifier: "about-roadmap-link");

    // Advanced

    /// Starts Ohm Setup over from the welcome screen.
    public static readonly SettingsItem RerunOnboarding = new(name: "rerunOnboarding", title: "Rerun onboarding");

    /// Opens Ohm Setup directly on Spaces review and customization.
    public static readonly SettingsItem ReviewAndCustomizeSetup = new(name: "reviewAndCustomizeSetup",
        title: "Review & Customize Setup…");

    /// Opens Ohm Setup to import tabs and Spaces from another browser.
    public static readonly SettingsItem ImportFromAnotherBrowser = new(name: "importFromAnotherBrowser",
        title: "Import from Another Browser…");

    /// Opens the Feature Flags subpage.
    public static readonly SettingsItem FeatureFlags = new(name: "featureFlags", title: "Feature Flags",
        accessibilityIdentifier: "settings-featureFlags");

    /// Importing and exporting browser data and bookmarks.
    public static readonly SettingsItem DataPortability = new(name: "dataPortability", title: "Import and export");

    // Search

    /// The search every Space follows unless it chose its own.
    public static readonly SettingsItem DefaultSearch = new(name: "defaultSearch", title: "Default search",
        accessibilityIdentifier: "default-search");

    /// The search a private window's Space follows unless it chose its own.
    public static readonly SettingsItem PrivateSearch = new(name: "privateSearch", title: "Private windows",
        accessibilityIdentifier: "private-search");

    public static readonly SettingsItem SearchSuggestions = new(name: "searchSuggestions", title: "Search suggestions",
        accessibilityIdentifier: "default-search-suggestions");

    public static readonly SettingsItem TabToSearchProviders = new(name: "tabToSearchProviders", title: "Tab to search providers",
        subtitle: "Type a provider’s name or shortcut and press Tab.", accessibilityIdentifier: "palette-tab-to-search");

    /// When a space after a provider's shortcut searches that provider; the
    /// line under it is what a person types for the choice made now.
    public static readonly SettingsItem SpaceToSearchProviders = new(name: "spaceToSearchProviders",
        title: "Space to search providers", accessibilityIdentifier: "palette-space-to-search");

    /// Whether the palette keeps rows under a header for their kind or blends them into one list.
    public static readonly SettingsItem ResultsLayout = new(name: "resultsLayout", title: "Layout", accessibilityIdentifier: "palette-layout");

    public static readonly SettingsItem ShowsTopHit = new(name: "showsTopHit", title: "Top Hit", accessibilityIdentifier: "palette-top-hit");

    public static readonly SettingsItem PrefersOpenTabs = new(name: "prefersOpenTabs", title: "Prefer open tabs",
        accessibilityIdentifier: "palette-prefer-open-tabs");

    public static readonly SettingsItem ShowsMatchReasons = new(name: "showsMatchReasons", title: "Show match reasons",
        subtitle: "Notes why each result is there, such as “Often visited” or “Already open”.",
        accessibilityIdentifier: "palette-shows-reasons");

    /// The kinds of result the palette shows as sections, in their order, each
    /// with how many rows it shows and whether it shows.
    public static readonly SettingsItem PaletteSections = new(name: "paletteSections", title: "Sections");

    /// Puts the palette's sections back in their default order.
    public static readonly SettingsItem ResetPaletteSectionOrder = new(name: "resetPaletteSectionOrder", title: "Reset Order",
        accessibilityIdentifier: "palette-reset-order");

    public static readonly SettingsItem ShowsSettingsPages = new(name: "showsSettingsPages", title: "Settings Pages",
        subtitle: "Finds Settings pages by name.", accessibilityIdentifier: "palette-source-settingsPages");

    public static readonly SettingsItem ShowsScopeFilters = new(name: "showsScopeFilters", title: "@ Filters",
        subtitle: "Type @tabs, @saved, @history, @actions or @spaces, then a space or Tab, to show only that kind.",
        accessibilityIdentifier: "palette-source-scopes");

    public static readonly SettingsItem ShowsCalculator = new(name: "showsCalculator", title: "Calculator",
        subtitle: "Answers arithmetic such as 24 * 7. Return copies the answer.", accessibilityIdentifier: "palette-source-calculator");

    public static readonly SettingsItem ShowsPasteAndGo = new(name: "showsPasteAndGo", title: "Paste and Go",
        subtitle: "Offers the address you copied when the palette opens.", accessibilityIdentifier: "palette-source-pasteAndGo");

    public static readonly SettingsItem PrefersSitesOverSearch = new(name: "prefersSitesOverSearch", title: "Sites before search",
        subtitle: "Type a space after a word to search it.", accessibilityIdentifier: "palette-prefers-sites");

    public static readonly SettingsItem CompletesInline = new(name: "completesInline", title: "Complete addresses inline",
        accessibilityIdentifier: "palette-completes-inline");

    public static readonly SettingsItem LearnsChoices = new(name: "learnsChoices", title: "Learn from my choices",
        accessibilityIdentifier: "palette-learns-choices");

    /// Forgets which results the person chose for what they typed, once they confirm.
    public static readonly SettingsItem ClearLearnedChoices = new(name: "clearLearnedChoices", title: "Clear Learned Choices…",
        accessibilityIdentifier: "palette-clear-learned");

    /// Every search provider by kind, each opened to its shortcuts and options
    /// and edited, and the ways to add one and restore the built-ins.
    public static readonly SettingsItem SearchProviders = new(name: "searchProviders", title: "Search providers");

    // Ad Blocking

    /// How much Ohm blocks on every page in every Space: Off, Balanced or Strict.
    public static readonly SettingsItem ContentBlockingLevel = new(name: "contentBlockingLevel", title: "Blocking",
        accessibilityIdentifier: "ad-blocking-level");

    /// Built-in filter lists that block ads, trackers, badware and breakages.
    public static readonly SettingsItem AdsAndTrackersFilterLists = new(name: "adsAndTrackersFilterLists",
        title: "Ads and Trackers");

    /// Built-in regional filter lists by language.
    public static readonly SettingsItem RegionalFilterLists = new(name: "regionalFilterLists", title: "Regional");

    /// Built-in filter lists that hide cookie notices and other annoyances.
    public static readonly SettingsItem AnnoyancesFilterLists = new(name: "annoyancesFilterLists", title: "Annoyances");

    /// When the filter lists were last brought up to date, and the button that updates them now.
    public static readonly SettingsItem FilterListUpdates = new(name: "filterListUpdates", title: "Updated",
        accessibilityIdentifier: "ad-blocking-update-now");

    /// The filter lists the person subscribes to by address, and the field that adds another.
    public static readonly SettingsItem CustomFilterLists = new(name: "customFilterLists", title: "Your Lists");

    /// The person's own filter rules, one per line.
    public static readonly SettingsItem CustomFilters = new(name: "customFilters", title: "My Filters");

    /// The sites where Ohm blocks nothing, each with a way to block on it again.
    public static readonly SettingsItem BlockingSites = new(name: "blockingSites", title: "Sites with Blocking Off");

    // Shortcuts

    /// Search, reset and grouped key recorders for every keyboard command.
    public static readonly SettingsItem Shortcuts = new(name: "shortcuts", title: "Shortcuts");

    // Feature Flags

    /// What a page in a tab out of sight keeps doing, as WebKit schedules it.
    public static readonly SettingsItem BackgroundTabActivity = new(name: "backgroundTabActivity",
        title: "Background tab activity",
        subtitle: "Throttle keeps background tabs working and uses more power. Applies to new tabs.",
        accessibilityIdentifier: "webkit-performance-background-tab-activity");

    /// Whether WebKit pages may draw faster than 60 frames a second.
    public static readonly SettingsItem AllowsHighFrameRate = new(name: "allowsHighFrameRate", title: "Allow 120 FPS",
        accessibilityIdentifier: "webkit-performance-allow-120-fps");

    /// The default engine's runtime feature flags list or embedded flags page.
    public static readonly SettingsItem EngineFeatureFlags = new(name: "engineFeatureFlags", title: "Feature Flags");

    // Appearance

    /// The window Appearance's choices change, drawn where Settings has no live sidebar beside it.
    public static readonly SettingsItem LookAndFeelPreview = new(name: "lookAndFeelPreview", title: "Appearance");

    /// Where the windows show a page's address, as one preview card for each place.
    public static readonly SettingsItem AddressBarPlacement = new(name: "addressBarPlacement", title: "Address bar",
        accessibilityIdentifier: "address-bar-placement");

    /// How the Space switcher shows every Space, as one preview card for icons and one for dots.
    public static readonly SettingsItem SpaceIconDisplay = new(name: "spaceIconDisplay", title: "Space icons");

    public static readonly SettingsItem SidebarOnRight = new(name: "sidebarOnRight", title: "Sidebar on right",
        accessibilityIdentifier: "sidebar-on-right");

    /// Whether tabs and the address field wear each Space's accent, and the color they wear instead.
    public static readonly SettingsItem FollowsSpaceAccent = new(name: "followsSpaceAccent", title: "Follow Space accent",
        accessibilityIdentifier: "follows-space-accent");

    /// Light, dark, or as the system is.
    public static readonly SettingsItem AppearanceMode = new(name: "appearanceMode", title: "Appearance",
        accessibilityIdentifier: "appearance-mode");

    public static readonly SettingsItem AnimatesSpacePages = new(name: "animatesSpacePages",
        title: "Animate pages when switching Spaces", accessibilityIdentifier: "animate-space-pages");

    public static readonly SettingsItem SidebarRevealDelay = new(name: "sidebarRevealDelay", title: "Sidebar hover delay",
        accessibilityIdentifier: "sidebar-reveal-delay");

    public static readonly SettingsItem SidebarSlideLength = new(name: "sidebarSlideLength", title: "Sidebar slide time",
        accessibilityIdentifier: "sidebar-slide-time");

    public static readonly SettingsItem RevealsSidebarInFullScreen = new(name: "revealsSidebarInFullScreen",
        title: "Show sidebar on hover in full screen", accessibilityIdentifier: "sidebar-fullscreen-reveal");

    public static readonly SettingsItem RevealsSidebarOnSpaceShortcut = new(name: "revealsSidebarOnSpaceShortcut",
        title: "Show sidebar when switching Spaces with shortcuts", accessibilityIdentifier: "sidebar-space-shortcut-reveal");

    /// The zoom every page starts at.
    public static readonly SettingsItem DefaultPageZoom = new(name: "defaultPageZoom", title: "Default page zoom",
        accessibilityIdentifier: "default-page-zoom-slider");

    /// How round tabs, pins and the sidebar's other rows are, as named presets.
    public static readonly SettingsItem CornerRadius = new(name: "cornerRadius", title: "Corner radius",
        accessibilityIdentifier: "tab-corner-radius");

    public static readonly SettingsItem TabSize = new(name: "tabSize", title: "Tab size", accessibilityIdentifier: "tab-scale");

    /// The room the sidebar keeps between its rows, bars and sections.
    public static readonly SettingsItem SidebarSpacing = new(name: "sidebarSpacing", title: "Spacing",
        accessibilityIdentifier: "sidebar-spacing");

    public static readonly SettingsItem PinLayout = new(name: "pinLayout", title: "Pin layout");

    public static readonly SettingsItem UsesWebsitePinColor = new(name: "usesWebsitePinColor", title: "Website colors for pins");

    public static readonly SettingsItem DimsUnloadedTabs = new(name: "dimsUnloadedTabs", title: "Dim unloaded tabs");

    /// How tabs show what their pages are doing.
    public static readonly SettingsItem TabStatusStyle = new(name: "tabStatusStyle", title: "Status");

    /// How much of the address the address field shows.
    public static readonly SettingsItem AddressDisplay = new(name: "addressDisplay", title: "Address");

    public static readonly SettingsItem TintsPaletteWithSpaceAccent = new(name: "tintsPaletteWithSpaceAccent",
        title: "Space accent in command palette");

    public static readonly SettingsItem ShowsCopyUrlButton = new(name: "showsCopyUrlButton", title: "Copy URL button");

    /// Whether copying or sharing a link leaves out its trackers.
    public static readonly SettingsItem CleansCopiedLinks = new(name: "cleansCopiedLinks", title: "Super Copy");

    public static readonly SettingsItem FoldersIconOnly = new(name: "foldersIconOnly", title: "Icon Only Folders",
        accessibilityIdentifier: "folder-icon-only");

    public static readonly SettingsItem FoldersShowTabCounts = new(name: "foldersShowTabCounts", title: "Show folder tab counts",
        accessibilityIdentifier: "folder-show-tab-counts");

    public static readonly SettingsItem GroupsShowTabCounts = new(name: "groupsShowTabCounts", title: "Show group tab counts",
        accessibilityIdentifier: "group-show-tab-counts");

    /// Whether a sidebar tab or pin shows its preview card.
    public static readonly SettingsItem PreviewsTabsOnHover = new(name: "previewsTabsOnHover", title: "Tabs");

    /// Whether a sidebar folder shows a card of its tabs.
    public static readonly SettingsItem PreviewsFoldersOnHover = new(name: "previewsFoldersOnHover", title: "Folders");

    /// The app's icon, chosen from Ohm's and the houses'.
    public static readonly SettingsItem AppIcon = new(name: "appIcon", title: "App icon");

    /// The fine tuning most people leave as it is, on a page of its own.
    public static readonly SettingsItem MoreCustomization = new(name: "moreCustomization", title: "More Customization",
        accessibilityIdentifier: "more-customization");

    /// Puts every Appearance choice back, once the person confirms.
    public static readonly SettingsItem ResetLookAndFeel = new(name: "resetLookAndFeel", title: "Reset All…",
        accessibilityIdentifier: "reset-look-and-feel");

    // More Customization

    public static readonly SettingsItem FitsSpaceIcons = new(name: "fitsSpaceIcons", title: "Fit Space icons to sidebar",
        accessibilityIdentifier: "space-icons-fit-sidebar");

    public static readonly SettingsItem SpaceIconScale = new(name: "spaceIconScale", title: "Space icon size",
        accessibilityIdentifier: "space-icon-size");

    public static readonly SettingsItem WindowBorderWidth = new(name: "windowBorderWidth", title: "Window border",
        accessibilityIdentifier: "window-border-width");

    /// How thick the sidebar's material is, from Ultra Thin to Ultra Thick.
    public static readonly SettingsItem SurfaceMaterial = new(name: "surfaceMaterial", title: "Material",
        accessibilityIdentifier: "surface-material");

    /// Whether the material and the text on it read light or dark.
    public static readonly SettingsItem SurfaceTone = new(name: "surfaceTone", title: "Material color",
        accessibilityIdentifier: "surface-material-color");

    public static readonly SettingsItem DarkSpaceDimming = new(name: "darkSpaceDimming", title: "Dim Space colors in dark",
        accessibilityIdentifier: "dark-space-dimming");

    public static readonly SettingsItem SidebarRevealWidth = new(name: "sidebarRevealWidth", title: "Sidebar hover area",
        accessibilityIdentifier: "sidebar-reveal-width");

    public static readonly SettingsItem PinsFillRow = new(name: "pinsFillRow", title: "Stretch pins to fill the row");

    /// Which tabs and pins wear a border in their color.
    public static readonly SettingsItem TabBorders = new(name: "tabBorders", title: "Color borders");

    public static readonly SettingsItem OutlinesSelectedTabs = new(name: "outlinesSelectedTabs",
        title: "Accent outline on selected tabs");

    /// Whether the selected tab lies on white paper or on the material.
    public static readonly SettingsItem SelectedTabStyle = new(name: "selectedTabStyle", title: "Selected tab",
        accessibilityIdentifier: "selected-tab-style");

    public static readonly SettingsItem SelectedTabOpacity = new(name: "selectedTabOpacity", title: "Selected tab opacity",
        accessibilityIdentifier: "selected-tab-opacity");

    public static readonly SettingsItem TintsSelectedPins = new(name: "tintsSelectedPins", title: "Tint selected pins",
        accessibilityIdentifier: "selected-pin-tint");

    public static readonly SettingsItem PinFill = new(name: "pinFill", title: "Pinned fill");

    public static readonly SettingsItem PinGlow = new(name: "pinGlow", title: "Selected tab glow");

    public static readonly SettingsItem HoverFill = new(name: "hoverFill", title: "Hover tint");

    public static readonly SettingsItem ShowsAudioVisualizer = new(name: "showsAudioVisualizer", title: "Audio visualizer");

    public static readonly SettingsItem AddressFill = new(name: "addressFill", title: "Color fill");

    public static readonly SettingsItem AddressBorder = new(name: "addressBorder", title: "Border");

    public static readonly SettingsItem UsesAccentWhenEditing = new(name: "usesAccentWhenEditing",
        title: "Accent outline while editing");

    public static readonly SettingsItem AnimatesIntoCommandPalette = new(name: "animatesIntoCommandPalette",
        title: "Animate into command palette");

    public static readonly SettingsItem FoldersTintTitle = new(name: "foldersTintTitle", title: "Tint Folder Title",
        accessibilityIdentifier: "folder-tint-title");

    public static readonly SettingsItem FoldersAlwaysVisible = new(name: "foldersAlwaysVisible",
        title: "Always show folder highlights", accessibilityIdentifier: "folder-always-show-highlights");

    public static readonly SettingsItem FoldersShowBorders = new(name: "foldersShowBorders", title: "Show folder color borders",
        accessibilityIdentifier: "folder-show-color-borders");

    public static readonly SettingsItem GroupsTintTitle = new(name: "groupsTintTitle", title: "Tint Group Name",
        accessibilityIdentifier: "group-tint-title");

    public static readonly SettingsItem GroupsAlwaysVisible = new(name: "groupsAlwaysVisible",
        title: "Always show group highlights", accessibilityIdentifier: "group-always-show-highlights");

    public static readonly SettingsItem GroupsShowBorders = new(name: "groupsShowBorders", title: "Show group color borders",
        accessibilityIdentifier: "group-show-color-borders");

    // A Space's Browsing

    /// What a Space searches with: the device's default, which it then follows, or a provider of its own.
    public static readonly SettingsItem SpaceSearch = new(name: "spaceSearch", title: "Search with",
        accessibilityIdentifier: "space-search-provider");

    /// Whether a Space suggests searches: as the device's default does, or on or off of its own.
    public static readonly SettingsItem SpaceSearchSuggestions = new(name: "spaceSearchSuggestions", title: "Search suggestions",
        accessibilityIdentifier: "space-search-suggestions");

    /// How long a Space's open tabs may go unused before they are archived.
    public static readonly SettingsItem CurrentTabCleanup = new(name: "currentTabCleanup", title: "Archive current tabs",
        accessibilityIdentifier: "space-tab-cleanup-policy");

    /// Archives the Space's unused open tabs now.
    public static readonly SettingsItem ArchiveCurrentTabsNow = new(name: "archiveCurrentTabsNow", title: "Archive Now");

    /// The way into Autofill, where the Space's passwords and codes live.
    public static readonly SettingsItem SpaceAutofill = new(name: "spaceAutofill", title: "Passwords and Autofill",
        accessibilityIdentifier: "space-settings-autofill");

    /// Whether each Space of a group shows its own pinned tabs.
    public static readonly SettingsItem SeparatePinnedTabs = new(name: "separatePinnedTabs", title: "Separate Pinned Tabs",
        accessibilityIdentifier: "space-separate-pinned-tabs");

    /// Whether each of the Space's downloads asks where it is saved.
    public static readonly SettingsItem AsksWhereToSaveDownloads = new(name: "asksWhereToSaveDownloads",
        title: "Ask where to save each download", accessibilityIdentifier: "space-download-save-panel");

    /// Where a Space's downloads land, and the way to choose another folder.
    public static readonly SettingsItem DownloadLocation = new(name: "downloadLocation", title: "Download location");

    // A Space's Privacy

    /// Whether the device owner must authenticate before the Space shows.
    public static readonly SettingsItem SpaceLock = new(name: "spaceLock", title: "Lock Space",
        accessibilityIdentifier: "private-space-toggle");

    /// How long the Space keeps its history.
    public static readonly SettingsItem KeepsHistory = new(name: "keepsHistory", title: "History",
        accessibilityIdentifier: "retention-history-picker");

    /// How long the Space keeps its archived tabs.
    public static readonly SettingsItem KeepsArchivedTabs = new(name: "keepsArchivedTabs", title: "Archived Tabs",
        accessibilityIdentifier: "retention-archive-picker");

    /// How long the Space keeps its download records.
    public static readonly SettingsItem KeepsDownloadRecords = new(name: "keepsDownloadRecords", title: "Download Records",
        accessibilityIdentifier: "retention-downloads-picker");

    // Privacy

    /// What the operating system lets Ohm reach.
    public static readonly SettingsItem SystemPermissions = new(name: "systemPermissions", title: "System permissions");

    /// Each Space, which opens that Space's own Privacy.
    public static readonly SettingsItem SpacePrivacyLinks = new(name: "spacePrivacyLinks", title: "Spaces");

    /// The Space whose privacy the page shows, picked on the page.
    public static readonly SettingsItem ChosenSpacePrivacy = new(name: "chosenSpacePrivacy", title: "Space");

    /// The live extensions registry and its controls for one Space.
    public static readonly SettingsItem SpaceExtensions = new(name: "spaceExtensions", title: "Extensions");

    // A Space's saved permissions, website data and clearing

    /// Each choice a Space saved for a site, with the menu that changes or forgets it.
    public static readonly SettingsItem SavedSitePermissions = new(name: "savedSitePermissions", title: "Site permissions");

    /// Asks before every site's saved choice in a Space is forgotten.
    public static readonly SettingsItem ResetSitePermissions = new(name: "resetSitePermissions", title: "Reset All…");

    /// The sites that keep data in a Space, with Remove for one and Remove All.
    public static readonly SettingsItem WebsiteData = new(name: "websiteData", title: "Website data");

    /// Clearing what a Space browsed within a time range, by category.
    public static readonly SettingsItem ClearBrowsingData = new(name: "clearBrowsingData", title: "Clear browsing data");

    public static readonly SettingsItem ShowsNowPlaying = new(name: "showsNowPlaying", title: "Now Playing",
        accessibilityIdentifier: "sidebar-widget-ohm.now-playing-toggle");

    public static IReadOnlyList<SettingsItem> All { get; } = [
        DefaultBrowser, StartupBehavior, StartsOnNewTab, DefaultSpace, AllowsFloatingSidebar, OffersTranslation,
        AutomaticallyTranslates, TranslationLanguages, ChecksSpelling, PictureInPicturePreview, ShowsPictureInPictureBorder,
        UsesSquarePictureInPictureCorners, AutomaticallyEntersPictureInPicture, FloatsVideoOnAppSwitch, FloatsVideoOnDesktopSwitch,
        FloatsMutedVideo, RedocksVideoOnFocus, AutomaticallyShowsDeveloperToolbar, ConfirmsQuit, FocusesNewTabs, FollowsMovedTabs,
        NewTabPosition, NewTabsJoinFolder, PinnedTabClose, SavedTabClose, UnloadedSavedTabsStay, SavedTabFaviconReturnsToSavedUrl,
        SplitFocusFollowsMouse, ShowsRecentTabs, TabTidying, SidebarWidgets, ExternalLinkDestination, ExternalLinkSpace,
        QuickWindowArchivePolicy, RemembersSpaceBySite, OpensPeekAutomatically, PeekModifier, DragsLinksToPeek, DimsPageBehindPeek,
        PeekSize, PeekOpenLength, TestPeek, LinkRoutes, AppIdentity, SoftwareUpdates, ReleaseNotes, ShareFeedback, ReportIssue,
        ViewRoadmap, RerunOnboarding, ReviewAndCustomizeSetup, ImportFromAnotherBrowser, FeatureFlags, DataPortability,
        DefaultSearch, PrivateSearch, SearchSuggestions, TabToSearchProviders,
        SpaceToSearchProviders, ResultsLayout, ShowsTopHit, PrefersOpenTabs, ShowsMatchReasons, PaletteSections, ResetPaletteSectionOrder,
        ShowsSettingsPages, ShowsScopeFilters, ShowsCalculator, ShowsPasteAndGo, PrefersSitesOverSearch, CompletesInline, LearnsChoices,
        ClearLearnedChoices, SearchProviders,
        ContentBlockingLevel, AdsAndTrackersFilterLists, RegionalFilterLists, AnnoyancesFilterLists,
        FilterListUpdates, CustomFilterLists, CustomFilters, BlockingSites, Shortcuts, BackgroundTabActivity, AllowsHighFrameRate,
        EngineFeatureFlags, LookAndFeelPreview, AddressBarPlacement, SpaceIconDisplay, SidebarOnRight, FollowsSpaceAccent,
        AppearanceMode, AnimatesSpacePages, SidebarRevealDelay, SidebarSlideLength, RevealsSidebarInFullScreen,
        RevealsSidebarOnSpaceShortcut, DefaultPageZoom, CornerRadius, TabSize, SidebarSpacing, PinLayout, UsesWebsitePinColor,
        DimsUnloadedTabs, TabStatusStyle, AddressDisplay, TintsPaletteWithSpaceAccent, ShowsCopyUrlButton, CleansCopiedLinks,
        FoldersIconOnly, FoldersShowTabCounts, GroupsShowTabCounts, PreviewsTabsOnHover, PreviewsFoldersOnHover, AppIcon,
        MoreCustomization, ResetLookAndFeel, FitsSpaceIcons, SpaceIconScale, WindowBorderWidth, SurfaceMaterial, SurfaceTone,
        DarkSpaceDimming, SidebarRevealWidth, PinsFillRow, TabBorders, OutlinesSelectedTabs, SelectedTabStyle, SelectedTabOpacity,
        TintsSelectedPins, PinFill, PinGlow, HoverFill, ShowsAudioVisualizer, AddressFill, AddressBorder, UsesAccentWhenEditing,
        AnimatesIntoCommandPalette, FoldersTintTitle, FoldersAlwaysVisible, FoldersShowBorders, GroupsTintTitle,
        GroupsAlwaysVisible, GroupsShowBorders, SpaceSearch, SpaceSearchSuggestions, CurrentTabCleanup, ArchiveCurrentTabsNow,
        SpaceAutofill, SeparatePinnedTabs, AsksWhereToSaveDownloads, DownloadLocation, SpaceLock, KeepsHistory, KeepsArchivedTabs,
        KeepsDownloadRecords, SystemPermissions, SpacePrivacyLinks, ChosenSpacePrivacy, SpaceExtensions, SavedSitePermissions,
        ResetSitePermissions, WebsiteData, ClearBrowsingData, ShowsNowPlaying
    ];

    #endregion

    #region Variables

    public string Name { get; }

    /// What the row is called.
    [Localized]
    public string Title { get; }

    /// The line under the row's title, where it has one.
    [Localized]
    public string? Subtitle { get; }

    /// The accessibility identifier the Mac's control for the row ships with,
    /// or null where it has none.
    public string? AccessibilityIdentifier { get; }

    /// The row's title.
    internal SettingsText TitleText => new SettingsItemTitleText(this);

    /// The row's subtitle, or null where it has none.
    internal SettingsText? SubtitleText => Subtitle is null ? null : new SettingsItemSubtitleText(this);

    #endregion

    #region Constructors

    private SettingsItem(string name, string title, string? subtitle = null, string? accessibilityIdentifier = null) {
        Name = name;
        Title = title;
        Subtitle = subtitle;
        AccessibilityIdentifier = accessibilityIdentifier;
    }

    #endregion

    #region Actions - Lookup

    public static SettingsItem? Named(string? name) => All.FirstOrDefault(item => item.Name == name);

    #endregion
}
