namespace OhmKernel.Contracts;

/// A Settings row the platform draws by hand, because what it shows comes from
/// the system or changes faster than a page is asked for: the default browser
/// status, the downloaded translation languages, the picture-in-picture
/// preview, Tidy, the sidebar's widgets, the link routes, the palette's sections,
/// the search providers, and Appearance's preview, cards, accent well and app
/// icons. Each platform draws every member
/// through its visitor, so a member added here fails to compile until each
/// platform draws it. A surface travels as its index in `All`, so `All` is
/// append-only.
[HasVisitor]
public sealed class SettingsSurface {
    #region Static Variables

    /// Whether Ohm is the default browser, checked again on request, and
    /// the platform's way to make it so.
    public static readonly SettingsSurface DefaultBrowser = new(name: "defaultBrowser");

    /// The languages the system has downloaded, each with the language it
    /// translates into without being asked, and the system's way to download
    /// more.
    public static readonly SettingsSurface TranslationLanguages = new(name: "translationLanguages");

    /// A picture-in-picture window as this device's appearance draws one.
    public static readonly SettingsSurface PictureInPicturePreview = new(name: "pictureInPicturePreview");

    /// Whether the sidebar offers Tidy, which can be turned on only where the
    /// system's model runs, with what Tidy is downloading or why it cannot run.
    public static readonly SettingsSurface TabTidying = new(name: "tabTidying");

    /// The sidebar widgets the platform registers, each turned on or off.
    public static readonly SettingsSurface SidebarWidgets = new(name: "sidebarWidgets");

    /// The routes that send matching links from other apps to a Space, each
    /// edited in place, moved or removed, and the way to add one.
    public static readonly SettingsSurface LinkRoutes = new(name: "linkRoutes");

    /// The running app's icon, name, version and build on About.
    public static readonly SettingsSurface AppIdentity = new(name: "appIdentity");

    /// Software update checks, channel and status on About, where the platform
    /// updates itself.
    public static readonly SettingsSurface SoftwareUpdates = new(name: "softwareUpdates");

    /// The link to this build's release notes on Ohm's site, carrying the
    /// running version and release channel.
    public static readonly SettingsSurface ReleaseNotes = new(name: "releaseNotes");

    /// Importing and exporting browser data and bookmarks on Advanced, with
    /// the platform's file panels and locked-Space gates.
    public static readonly SettingsSurface DataPortability = new(name: "dataPortability");

    /// The kinds of result the palette shows as sections, in the person's
    /// order, each moved, shown or not, and given how many rows it shows.
    public static readonly SettingsSurface PaletteSections = new(name: "paletteSections");

    /// Every search provider by kind, each opened to its shortcuts and options
    /// and edited, and the ways to add one and to restore the built-ins.
    public static readonly SettingsSurface SearchProviders = new(name: "searchProviders");

    /// Built-in Ads and Trackers filter lists, each with its own switch and failure note.
    public static readonly SettingsSurface AdsAndTrackersFilterLists = new(name: "adsAndTrackersFilterLists");

    /// Built-in Regional filter lists, each with its own switch and failure note.
    public static readonly SettingsSurface RegionalFilterLists = new(name: "regionalFilterLists");

    /// Built-in Annoyances filter lists, each with its own switch and failure note.
    public static readonly SettingsSurface AnnoyancesFilterLists = new(name: "annoyancesFilterLists");

    /// When the filter lists were last updated, with the Update Now button.
    public static readonly SettingsSurface FilterListUpdates = new(name: "filterListUpdates");

    /// The filter lists the person subscribes to by address, with the field that adds another.
    public static readonly SettingsSurface CustomFilterLists = new(name: "customFilterLists");

    /// The person's own filter rules editor, with Revert and Save.
    public static readonly SettingsSurface CustomFilters = new(name: "customFilters");

    /// The sites where Ohm blocks nothing, with search over long lists and a button to turn blocking back on.
    public static readonly SettingsSurface BlockingSites = new(name: "blockingSites");

    /// The keyboard shortcuts editor: search, Reset All, and grouped key recorders.
    public static readonly SettingsSurface Shortcuts = new(name: "shortcuts");

    /// The default engine's feature flag surface (WebKit's flag list on the Mac, Chromium's embedded flags page).
    public static readonly SettingsSurface EngineFeatureFlags = new(name: "engineFeatureFlags");

    /// The window Appearance's choices change, beside the form or in each
    /// group where there is no room, where Settings has no live sidebar beside
    /// it.
    public static readonly SettingsSurface LookAndFeelPreview = new(name: "lookAndFeelPreview");

    /// One preview card for each place the windows show a page's address,
    /// the chosen one marked, each choosing its place.
    public static readonly SettingsSurface AddressBarPlacement = new(name: "addressBarPlacement");

    /// One preview card for each way the Space switcher shows Spaces, the
    /// chosen one marked, each choosing its way.
    public static readonly SettingsSurface SpaceIconDisplay = new(name: "spaceIconDisplay");

    /// Whether tabs and the address field follow each Space's accent, and the
    /// color well that picks the one they wear instead, which keeps its place
    /// while the Space's accent is in charge.
    public static readonly SettingsSurface AppearanceAccent = new(name: "appearanceAccent");

    /// The app's icons to choose from, Ohm's and the houses', as the system
    /// draws them.
    public static readonly SettingsSurface AppIcon = new(name: "appIcon");

    /// Where a Space's downloads land, the platform's folder panel that
    /// chooses another, the way back to the platform's own folder, and why
    /// the last choice failed.
    public static readonly SettingsSurface DownloadLocation = new(name: "downloadLocation");

    /// Whether the device owner must authenticate before a Space shows, as
    /// the switch this device names for its own way of asking, and that the
    /// lock is changing while it does.
    public static readonly SettingsSurface SpaceLock = new(name: "spaceLock");

    /// What the operating system lets Ohm reach, each with the way to ask
    /// for it or open the system's settings.
    public static readonly SettingsSurface SystemPermissions = new(name: "systemPermissions");

    /// A Space picked on the page and its privacy, where Spaces have no pages
    /// of their own in Settings.
    public static readonly SettingsSurface ChosenSpacePrivacy = new(name: "chosenSpacePrivacy");

    /// The live extensions registry and its controls for one Space.
    public static readonly SettingsSurface SpaceExtensions = new(name: "spaceExtensions");

    /// Each choice a Space saved for a site, with the menu that allows,
    /// blocks or forgets it, or that it saved none.
    public static readonly SettingsSurface SavedSitePermissions = new(name: "savedSitePermissions");

    /// The sites that keep data in a Space, as the engines list them: a
    /// field that finds one, Remove for each, Remove All, and what a removal
    /// or a listing left out.
    public static readonly SettingsSurface WebsiteData = new(name: "websiteData");

    /// Clearing what a Space browsed: the time range and the categories the
    /// person chooses, Clear, and how the last clearing went.
    public static readonly SettingsSurface ClearBrowsingData = new(name: "clearBrowsingData");

    public static IReadOnlyList<SettingsSurface> All { get; } = [
        DefaultBrowser, TranslationLanguages, PictureInPicturePreview, TabTidying, SidebarWidgets, LinkRoutes,
        AppIdentity, SoftwareUpdates, ReleaseNotes, DataPortability, PaletteSections, SearchProviders,
        AdsAndTrackersFilterLists, RegionalFilterLists, AnnoyancesFilterLists, FilterListUpdates,
        CustomFilterLists, CustomFilters, BlockingSites, Shortcuts, EngineFeatureFlags, LookAndFeelPreview,
        AddressBarPlacement, SpaceIconDisplay, AppearanceAccent, AppIcon, DownloadLocation, SpaceLock, SystemPermissions,
        ChosenSpacePrivacy, SpaceExtensions, SavedSitePermissions, WebsiteData, ClearBrowsingData
    ];

    #endregion

    #region Variables

    public string Name { get; }

    #endregion

    #region Constructors

    private SettingsSurface(string name) {
        Name = name;
    }

    #endregion

    #region Actions - Lookup

    public static SettingsSurface? Named(string? name) => All.FirstOrDefault(surface => surface.Name == name);

    #endregion
}
