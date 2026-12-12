namespace OhmKernel.Contracts;

/// One group of rows on a Settings page, with the heading the Mac gives it,
/// or none where the Mac draws the group without one. A group is known by its
/// section alone. A section travels as its index in `All`, so `All` is
/// append-only.
public sealed class SettingsSection {
    #region Static Variables

    // General

    public static readonly SettingsSection DefaultBrowser = new(name: "defaultBrowser", title: null);
    public static readonly SettingsSection Startup = new(name: "startup", title: "Startup");
    public static readonly SettingsSection Sidebar = new(name: "sidebar", title: "Sidebar");
    public static readonly SettingsSection Translation = new(name: "translation", title: "Translation");
    public static readonly SettingsSection TranslationLanguages = new(name: "translationLanguages",
        title: "Translate automatically from");
    public static readonly SettingsSection Webpages = new(name: "webpages", title: "Webpages");
    public static readonly SettingsSection PictureInPicture = new(name: "pictureInPicture", title: "Picture in Picture");
    public static readonly SettingsSection Developer = new(name: "developer", title: "Developer");
    public static readonly SettingsSection Quitting = new(name: "quitting", title: "Quitting");

    // Tabs

    public static readonly SettingsSection NewTabs = new(name: "newTabs", title: "New tabs");
    public static readonly SettingsSection PinnedAndSavedTabs = new(name: "pinnedAndSavedTabs", title: "Pinned and saved tabs");
    public static readonly SettingsSection SplitView = new(name: "splitView", title: "Split View");
    public static readonly SettingsSection Switching = new(name: "switching", title: "Switching");
    public static readonly SettingsSection Tidy = new(name: "tidy", title: "Tidy");
    public static readonly SettingsSection SidebarWidgets = new(name: "sidebarWidgets", title: "Sidebar widgets");

    // Links

    public static readonly SettingsSection ExternalLinks = new(name: "externalLinks", title: "Links from other apps");
    public static readonly SettingsSection QuickWindow = new(name: "quickWindow", title: "Quick Window");
    public static readonly SettingsSection Peek = new(name: "peek", title: "Peek");
    public static readonly SettingsSection Routing = new(name: "routing", title: "Routing");

    // About

    public static readonly SettingsSection AppIdentity = new(name: "appIdentity", title: null);
    public static readonly SettingsSection SoftwareUpdates = new(name: "softwareUpdates", title: "Software updates");
    public static readonly SettingsSection ReleaseNotes = new(name: "releaseNotes", title: null);
    public static readonly SettingsSection CommunityAndSupport = new(name: "communityAndSupport", title: "Community and support");

    // Advanced

    public static readonly SettingsSection Setup = new(name: "setup", title: "Setup");
    public static readonly SettingsSection FeatureFlags = new(name: "featureFlags", title: null);
    public static readonly SettingsSection ImportAndExport = new(name: "importAndExport", title: "Import and export");

    // Search

    public static readonly SettingsSection Search = new(name: "search", title: "Search");
    public static readonly SettingsSection Results = new(name: "results", title: "Results");
    public static readonly SettingsSection PaletteSections = new(name: "paletteSections", title: "Sections");
    public static readonly SettingsSection AlsoShow = new(name: "alsoShow", title: "Also show");
    public static readonly SettingsSection Typing = new(name: "typing", title: "Typing");
    public static readonly SettingsSection SearchProviders = new(name: "searchProviders", title: null);

    // Ad Blocking

    public static readonly SettingsSection ContentBlockingLevel = new(name: "contentBlockingLevel", title: null);
    public static readonly SettingsSection AdsAndTrackers = new(name: "adsAndTrackers", title: "Ads and Trackers");
    public static readonly SettingsSection RegionalFilterLists = new(name: "regionalFilterLists", title: "Regional");
    public static readonly SettingsSection AnnoyancesFilterLists = new(name: "annoyancesFilterLists", title: "Annoyances");
    public static readonly SettingsSection FilterListUpdates = new(name: "filterListUpdates", title: null);
    public static readonly SettingsSection CustomFilterLists = new(name: "customFilterLists", title: "Your Lists");
    public static readonly SettingsSection CustomFilters = new(name: "customFilters", title: "My Filters");
    public static readonly SettingsSection BlockingSites = new(name: "blockingSites", title: "Sites with Blocking Off");

    // Shortcuts

    public static readonly SettingsSection Shortcuts = new(name: "shortcuts", title: null);

    // Feature Flags

    public static readonly SettingsSection Performance = new(name: "performance", title: "Performance");
    public static readonly SettingsSection EngineFeatureFlags = new(name: "engineFeatureFlags", title: null);

    // Appearance

    public static readonly SettingsSection LookAndFeelPreview = new(name: "lookAndFeelPreview", title: null);
    public static readonly SettingsSection AddressBar = new(name: "addressBar", title: "Address bar");
    public static readonly SettingsSection SpaceIcons = new(name: "spaceIcons", title: "Space icons");
    public static readonly SettingsSection Window = new(name: "window", title: "Window");
    public static readonly SettingsSection TabsAndPins = new(name: "tabsAndPins", title: "Tabs and pins");
    public static readonly SettingsSection TabStatus = new(name: "tabStatus", title: "Tab status");
    public static readonly SettingsSection AddressField = new(name: "addressField", title: "Address field");
    public static readonly SettingsSection Folders = new(name: "folders", title: "Folders");
    public static readonly SettingsSection Groups = new(name: "groups", title: "Groups");

    /// Which sidebar rows preview themselves, where only the pointer resting on one does.
    public static readonly SettingsSection HoverPreviews = new(name: "hoverPreviews", title: "Preview hover");

    /// Which sidebar rows preview themselves, where a finger holding one does too.
    public static readonly SettingsSection HoldPreviews = new(name: "holdPreviews", title: "Previews");

    public static readonly SettingsSection Page = new(name: "page", title: "Page");
    public static readonly SettingsSection AppIcon = new(name: "appIcon", title: "App icon");
    public static readonly SettingsSection MoreCustomization = new(name: "moreCustomization", title: null);
    public static readonly SettingsSection LookAndFeelReset = new(name: "lookAndFeelReset", title: null);

    // A Space's Browsing

    /// What a Space searches with, its suggestions and when it archives tabs.
    public static readonly SettingsSection SpaceBrowsing = new(name: "spaceBrowsing", title: "Browsing");
    /// The way into Autofill from a Space's Browsing.
    public static readonly SettingsSection SpaceAutofill = new(name: "spaceAutofill", title: null);
    /// Whether a group's Spaces show their own pinned tabs.
    public static readonly SettingsSection SpacePinnedTabs = new(name: "spacePinnedTabs", title: null);
    /// Where a Space's downloads go.
    public static readonly SettingsSection SpaceDownloads = new(name: "spaceDownloads", title: "Downloads");

    // A Space's Privacy

    /// Whether a Space asks the device owner before it shows.
    public static readonly SettingsSection SpaceLock = new(name: "spaceLock", title: "Lock");
    /// How long a Space keeps each kind of record.
    public static readonly SettingsSection Keep = new(name: "keep", title: "Keep");

    // Privacy

    /// What the operating system lets Ohm reach.
    public static readonly SettingsSection SystemPermissions = new(name: "systemPermissions", title: "System permissions");
    /// Each Space, opening its own Privacy.
    public static readonly SettingsSection SpacesPrivacy = new(name: "spacesPrivacy", title: "Spaces");

    /// A Space picked on the page itself and its privacy, where Spaces have no pages of their own in Settings.
    public static readonly SettingsSection ChosenSpacePrivacy = new(name: "chosenSpacePrivacy", title: null);

    /// The live extensions registry and its controls for one Space.
    public static readonly SettingsSection SpaceExtensions = new(name: "spaceExtensions", title: null);

    /// The choices a Space saved for sites.
    public static readonly SettingsSection SitePermissions = new(name: "sitePermissions", title: "Site permissions");

    /// The sites that keep data in a Space.
    public static readonly SettingsSection WebsiteData = new(name: "websiteData", title: "Website data");

    /// Clearing what a Space browsed within a time range.
    public static readonly SettingsSection ClearBrowsingData = new(name: "clearBrowsingData", title: "Clear browsing data");

    /// The note that a group's Spaces share a Space's privacy, on its own after the other groups.
    public static readonly SettingsSection SpaceGroupSharing = new(name: "spaceGroupSharing", title: null);

    public static IReadOnlyList<SettingsSection> All { get; } = [
        DefaultBrowser, Startup, Sidebar, Translation, TranslationLanguages, Webpages, PictureInPicture, Developer, Quitting,
        NewTabs, PinnedAndSavedTabs, SplitView, Switching, Tidy, SidebarWidgets, ExternalLinks, QuickWindow, Peek, Routing,
        AppIdentity, SoftwareUpdates, ReleaseNotes, CommunityAndSupport, Setup, FeatureFlags, ImportAndExport,
        Search, Results, PaletteSections, AlsoShow, Typing, SearchProviders,
        ContentBlockingLevel, AdsAndTrackers, RegionalFilterLists, AnnoyancesFilterLists, FilterListUpdates,
        CustomFilterLists, CustomFilters, BlockingSites, Shortcuts, Performance, EngineFeatureFlags,
        LookAndFeelPreview, AddressBar, SpaceIcons, Window, TabsAndPins, TabStatus, AddressField, Folders, Groups,
        HoverPreviews, HoldPreviews, Page, AppIcon, MoreCustomization, LookAndFeelReset, SpaceBrowsing, SpaceAutofill, SpacePinnedTabs,
        SpaceDownloads, SpaceLock, Keep, SystemPermissions, SpacesPrivacy, ChosenSpacePrivacy, SpaceExtensions,
        SitePermissions, WebsiteData, ClearBrowsingData, SpaceGroupSharing
    ];

    #endregion

    #region Variables

    public string Name { get; }

    /// The group's heading, or null where it has none.
    [Localized]
    public string? Title { get; }

    /// The group's heading as text, or null where it has none.
    internal SettingsText? TitleText => Title is null ? null : new SettingsSectionTitleText(this);

    #endregion

    #region Constructors

    private SettingsSection(string name, string? title) {
        Name = name;
        Title = title;
    }

    #endregion

    #region Actions - Lookup

    public static SettingsSection? Named(string? name) => All.FirstOrDefault(section => section.Name == name);

    #endregion
}
