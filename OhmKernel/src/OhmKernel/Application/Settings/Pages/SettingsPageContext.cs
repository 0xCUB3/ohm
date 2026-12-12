using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// What a Settings page's descriptions may read while the core answers it: the
/// device's platform, what its engines and operating system offer, the app's
/// preferences and the workspace that keeps them, the device's link
/// preferences and appearance, the session of the workspace the page is
/// shown for and its kind, the device's search providers and where each
/// Space's downloads go, and, for a tab of a Space's page, that Space. It is
/// made once for each answer; nothing here is named for one row or one page.
internal sealed class SettingsPageContext {
    #region Variables

    /// The device class the page is shown on.
    internal DevicePlatform Platform { get; }
    internal bool HasNativeLoginDevelopment { get; }

    /// The workspace the page is shown for.
    internal Guid WorkspaceId { get; }

    /// The session of that workspace.
    internal SessionState Session { get; }

    /// What kind of workspace it is: private, practice or persistent.
    internal WorkspaceKind WorkspaceKind { get; }

    /// The app's behavior preferences the workspace follows.
    internal AppPreferences Preferences { get; }

    /// The workspace that keeps those preferences: the page's own, or, for a
    /// workspace that keeps none, the persistent one.
    internal Guid PreferencesWorkspaceId { get; }

    /// This device's link preferences.
    internal LinkPreferences Links { get; }

    /// How Ohm looks on this device.
    internal DeviceAppearance Appearance { get; }

    /// The search providers this device offers, and its defaults.
    internal SearchCatalog Search { get; }

    /// Ad blocking on this device: the level, whether lists differ from it,
    /// built-in and custom lists, and the person's own filters.
    internal FilterLists FilterLists { get; }

    /// How this device shows pages: default zoom, background activity and high
    /// frame rate.
    internal PagePreferences Pages { get; }

    /// The registered default engine, or null while no engine is registered.
    internal EngineKind? DefaultEngine { get; }

    /// The Spaces of the session that are not being deleted, in order.
    internal IReadOnlyList<SpaceState> Spaces => Session.StayingSpaces;

    /// The Space a launch opens.
    internal Guid? LaunchSpaceId => Window.LaunchSpace(Session)?.Id;

    /// The Space shown in the window asking for its page, where one was named.
    internal Guid? SelectedSpaceId { get; }

    /// The Space whose page's tab is shown. Only a tab of a Space's page reads
    /// it; any other page asking for it is a programming error.
    internal SpaceState Space => space ?? throw new InvalidOperationException("Only a tab of a Space's page has a Space.");

    /// Where the downloads of the shown Space go on this device: the device's
    /// Downloads folder, asking nothing, while it keeps none of its own.
    internal SpaceDownloadPreferences SpaceDownloads =>
        downloads.FirstOrDefault(preferences => preferences.SpaceId == Space.Id) ?? new(Space.Id, AsksWhereToSave: false, Folder: null);

    /// The primary of the shown Space's group while the group holds other
    /// Spaces, whose sign-ins, history and site data they all share, or null
    /// for a Space on its own.
    internal SpaceState? SharingPrimary => Session.GroupOf(Space.Id) is { Members.Count: > 1 } group ? group.Primary : null;

    /// The choices the shown Space keeps for sites, its group's.
    internal IReadOnlyList<SitePermissionRecordState> SpacePermissions => spacePermissions;

    private readonly SpaceState? space;
    private readonly IReadOnlyList<SpaceDownloadPreferences> downloads;
    private readonly IReadOnlyList<SitePermissionRecordState> spacePermissions;

    private readonly IReadOnlyCollection<EngineCapability> capabilities;
    private readonly IReadOnlyCollection<OperatingSystemFeature> systemFeatures;

    #endregion

    #region Constructors

    private SettingsPageContext(DevicePlatform platform, Guid workspaceId, SessionState session, WorkspaceKind workspaceKind,
        AppPreferences preferences, Guid preferencesWorkspaceId, LinkPreferences links, DeviceAppearance appearance,
        IReadOnlyCollection<EngineCapability> capabilities, IReadOnlyCollection<OperatingSystemFeature> systemFeatures,
        SearchCatalog search, FilterLists filterLists, PagePreferences pages, EngineKind? defaultEngine,
        IReadOnlyList<SpaceDownloadPreferences> downloads, SpaceState? space, IReadOnlyList<SitePermissionRecordState> spacePermissions,
        Guid? selectedSpaceId, bool hasNativeLoginDevelopment) {
        Platform = platform;
        HasNativeLoginDevelopment = hasNativeLoginDevelopment;
        WorkspaceId = workspaceId;
        Session = session;
        WorkspaceKind = workspaceKind;
        Preferences = preferences;
        PreferencesWorkspaceId = preferencesWorkspaceId;
        Links = links;
        Appearance = appearance;
        this.capabilities = capabilities;
        this.systemFeatures = systemFeatures;
        Search = search;
        FilterLists = filterLists;
        Pages = pages;
        DefaultEngine = defaultEngine;
        this.downloads = downloads;
        this.space = space;
        this.spacePermissions = spacePermissions;
        SelectedSpaceId = selectedSpaceId;
    }

    #endregion

    #region Actions - Creation

    /// The context of a page shown for `workspaceId`, on a system that offers
    /// `systemFeatures`, or `UnknownWorkspace`; for a tab of a Space's page,
    /// the Space `spaceId` names, or `UnknownSpace` for one the workspace
    /// does not hold.
    internal static SettingsPageContext Create(OhmApp app, Guid workspaceId, IReadOnlyList<OperatingSystemFeature> systemFeatures,
        Guid? spaceId = null, Guid? windowId = null) {
        ArgumentNullException.ThrowIfNull(systemFeatures);
        var device = app.Device;
        var workspace = device.Workspace(workspaceId);
        var session = workspace.Current;
        Guid owner = device.AppPreferenceOwner(workspace);
        var engines = app.RegisteredEngines();
        var defaultEngine = engines.Engines.FirstOrDefault(engine => engine.IsDefault)?.Kind;
        var space = spaceId is { } id ? session.Space(id) ?? throw new Rejected(new UnknownSpace(id)) : null;
        IReadOnlyList<SitePermissionRecordState> permissions = [];
        if (space is not null) {
            var groups = device.PermissionGroups();
            lock (device.Gate) permissions = device.PermissionRecords(space.Id, groups);
        }
        var window = windowId is { } requestingWindow ? device.OpenWindow(requestingWindow) : null;
        var shown = window?.WorkspaceId == workspaceId ? window.ShownSpaceId : (Guid?)null;
        return new(device.Platform, workspaceId, session, workspace.Kind, workspace.Preferences(session), owner, device.Links,
            device.Appearance, engines.Offered, [.. systemFeatures], device.SearchCatalog, app.Filters.States(), device.Pages,
            defaultEngine, device.Downloads, space, permissions, shown, app.HasNativeLoginTestSession && workspace.Kind.KeepsFile);
    }

    #endregion

    #region Actions - Offering

    /// Whether this device's engines offer `capability`.
    internal bool Offers(EngineCapability capability) => capabilities.Contains(capability);

    /// Whether this device's operating system offers `feature`.
    internal bool Offers(OperatingSystemFeature feature) => systemFeatures.Contains(feature);

    #endregion
}
