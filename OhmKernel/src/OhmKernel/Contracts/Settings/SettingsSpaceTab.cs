using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A tab of one Space's page in Settings, in tab-bar order. A platform matches
/// Settings search queries locally against each member's localized `Title` and
/// `SearchTerms` in the person's language, because the core does not hold
/// translations. A tab whose content the core describes carries that page,
/// which `SettingsSpaceTabContent` answers for one Space. A tab travels as
/// its index in `All`, so `All` is append-only.
public sealed class SettingsSpaceTab {
    #region Static Variables

    public static readonly SettingsSpaceTab Appearance = new(
        name: "appearance",
        title: "Appearance",
        searchTerms: "ohm studio name icon emblem colors theme banner background sidebar pattern gradient accent",
        destination: SettingsDestination.Spaces);

    public static readonly SettingsSpaceTab Browsing = new(
        name: "browsing",
        title: "Browsing",
        searchTerms: "search engine suggestions archive tabs cleanup downloads folder save location delete Space",
        page: new SpaceBrowsingSettingsPage());

    public static readonly SettingsSpaceTab Privacy = new(
        name: "privacy",
        title: "Privacy",
        searchTerms: "privacy lock Touch ID password private history retention archive downloads records content blocking ads trackers site permissions camera microphone location notifications",
        page: new SpacePrivacySettingsPage());

    public static readonly SettingsSpaceTab Extensions = new(
        name: "extensions",
        title: "Extensions",
        searchTerms: "extensions add-ons Chrome Web Store install remove",
        destination: SettingsDestination.Extensions,
        requiredCapability: EngineCapability.Extensions,
        page: new SpaceExtensionsSettingsPage());

    /// Every per-Space settings tab, in tab-bar order.
    public static IReadOnlyList<SettingsSpaceTab> All { get; } = [Appearance, Browsing, Privacy, Extensions];

    #endregion

    #region Variables

    public string Name { get; }

    /// The tab's visible label.
    [Localized]
    public string Title { get; }

    /// Words that find this Space tab from the Settings search field.
    [Localized]
    public string SearchTerms { get; }

    /// The Settings destination whose subject this tab holds for one Space, so
    /// a request for that destination opens this tab instead.
    public SettingsDestination? Destination { get; }

    /// The engine capability the tab's subject depends on, or null.
    public EngineCapability? RequiredCapability { get; }

    private readonly Func<DevicePlatform, bool> supportedOn;

    /// The page the core describes for the tab, or null where the platform
    /// still draws the tab itself.
    private readonly SettingsPageDescription? page;

    #endregion

    #region Constructors

    private SettingsSpaceTab(string name, string title, string searchTerms,
        SettingsDestination? destination = null, EngineCapability? requiredCapability = null,
        Func<DevicePlatform, bool>? supportedOn = null, SettingsPageDescription? page = null) {
        Name = name;
        Title = title;
        SearchTerms = searchTerms;
        Destination = destination;
        RequiredCapability = requiredCapability;
        this.supportedOn = supportedOn ?? (platform => platform.ListsSpacesInSettings);
        this.page = page;
    }

    #endregion

    #region Actions - Lookup

    public static SettingsSpaceTab? Named(string? name) => All.FirstOrDefault(tab => tab.Name == name);

    /// The tab that holds `destination` for one Space, if any.
    public static SettingsSpaceTab? Holding(SettingsDestination destination) {
        ArgumentNullException.ThrowIfNull(destination);
        return All.FirstOrDefault(tab => tab.Destination == destination);
    }

    /// Whether `platform` supports this per-Space tab, by its capabilities.
    public bool SupportsPlatform(DevicePlatform platform) {
        ArgumentNullException.ThrowIfNull(platform);
        return supportedOn(platform);
    }

    /// Whether an engine roster supporting `supports` offers this tab.
    public bool IsOffered(Func<EngineCapability, bool> supports) {
        ArgumentNullException.ThrowIfNull(supports);
        return RequiredCapability is not { } required || supports(required);
    }

    /// Whether `platform` and an engine roster supporting `supports` offer this
    /// tab.
    public bool IsOffered(DevicePlatform platform, Func<EngineCapability, bool> supports) {
        ArgumentNullException.ThrowIfNull(platform);
        return supportedOn(platform) && IsOffered(supports);
    }

    #endregion

    #region Actions - Page

    /// The tab's content for the Space `context` holds. Asking for a tab
    /// whose content the core does not describe is a programming error: a
    /// platform asks only for the tabs it draws from the core.
    internal SettingsPageContentAnswer Content(SettingsPageContext context) {
        ArgumentNullException.ThrowIfNull(context);
        if (page is null) throw new InvalidOperationException($"The core does not describe the {Name} tab of a Space's page.");
        return new(new SettingsSpaceTabTitleText(this), page.Offered(context));
    }

    #endregion
}
