using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A page of Settings across every Ohm shell: its shipped `Name` (from which
/// the `settings-<name>` row and `settings-form-<name>` form accessibility
/// identifiers derive), its localized labels and search vocabulary, its SF
/// Symbol and brand tile color, where it sits in the sidebar, any parent page
/// it opens from, the engine capability its subject needs, and which platform
/// capabilities offer it. A platform matches Settings search queries locally
/// against each member's localized `Title`, `NavigationTitle`, `Subtitle`, and
/// `SearchTerms` in the person's language, because the core does not hold
/// translations. A destination whose page the core describes carries that
/// page, which `SettingsPageContent` answers. A destination travels as its
/// index in `All`, so `All` is append-only.
public sealed class SettingsDestination {
    #region Static Variables

    // Ohm's house brand colors, matching OhmBrandPalette in RGB.
    private static readonly BrandColor OhmBlue = new(190.0 / 255.0, 78.0 / 255.0, 32.0 / 255.0);
    private static readonly BrandColor Sky = new(98.0 / 255.0, 169.0 / 255.0, 216.0 / 255.0);
    private static readonly BrandColor Butter = new(242.0 / 255.0, 193.0 / 255.0, 78.0 / 255.0);
    private static readonly BrandColor Coral = new(233.0 / 255.0, 96.0 / 255.0, 75.0 / 255.0);
    private static readonly BrandColor Sage = new(141.0 / 255.0, 191.0 / 255.0, 154.0 / 255.0);

    public static readonly SettingsDestination General = new(
        name: "general",
        title: "General",
        subtitle: "Browsing and startup",
        searchTerms: "browser startup default Space typing spelling spell check text editing Picture in Picture video developer toolbar localhost local pages translation system permissions access camera microphone location notifications passkeys files folders downloads allow blocked repair new tab floating sidebar",
        symbol: "gearshape.fill",
        color: OhmBlue,
        placement: SettingsSidebarPlacement.Leading,
        page: new GeneralSettingsPage());

    public static readonly SettingsDestination Tabs = new(
        name: "tabs",
        title: "Tabs",
        subtitle: "New, pinned and saved tabs",
        searchTerms: "focus switch new tabs follow move between Spaces Command-click middle-click Shift pinned saved close resume restore root URL favicon Split View focus follows mouse pointer sidebar widgets Now Playing media cards",
        symbol: "square.fill.on.square.fill",
        color: Sky,
        placement: SettingsSidebarPlacement.Leading,
        page: new TabsSettingsPage());

    public static readonly SettingsDestination Search = new(
        name: "search",
        title: "Search",
        subtitle: "Search engine, command palette and site searches",
        searchTerms: "search engine Google suggestions command palette address bar results order top hit blended sections complete addresses inline autocomplete learn choices clear site searches shortcuts Tab YouTube Wikipedia scopes calculator paste and go reasons",
        symbol: "magnifyingglass",
        color: Butter,
        placement: SettingsSidebarPlacement.Leading,
        page: new SearchSettingsPage());

    public static readonly SettingsDestination LookAndFeel = new(
        name: "lookAndFeel",
        title: "Appearance",
        subtitle: "Window, tabs, zoom and motion",
        searchTerms: "look and feel theme accent color transparency page zoom percentage sidebar left right borderless window fullscreen layout interface animation motion page cards folder groups highlights counts borders preview density spacing padding scale icons space size fit automatic",
        symbol: "paintpalette.fill",
        color: Coral,
        placement: SettingsSidebarPlacement.Leading,
        page: new LookAndFeelSettingsPage());

    public static readonly SettingsDestination Links = new(
        name: "links",
        title: "Links",
        subtitle: "Mini Window and Peek",
        searchTerms: "external apps Mini Window Quick Window Peek pinned saved routing open",
        symbol: "link",
        color: Sage,
        placement: SettingsSidebarPlacement.Leading,
        page: new LinksSettingsPage());

    public static readonly SettingsDestination Engines = new(
        name: "engines",
        title: "Engines",
        subtitle: "Default engine and website rules",
        searchTerms: "Chromium WebKit hybrid default browser engine websites rules protected video DRM compatibility",
        symbol: "cpu.fill",
        color: OhmBlue,
        placement: SettingsSidebarPlacement.Leading,
        supportedOn: platform => platform.SupportsMultipleEngines);

    public static readonly SettingsDestination Shortcuts = new(
        name: "shortcuts",
        title: "Shortcuts",
        subtitle: "Keyboard commands",
        searchTerms: "keyboard keys commands rebind remap hotkeys navigation tabs Spaces page",
        symbol: "keyboard.fill",
        color: Butter,
        placement: SettingsSidebarPlacement.Leading,
        supportedOn: platform => platform.SupportsShortcutCustomization,
        page: new ShortcutsSettingsPage());

    public static readonly SettingsDestination Spaces = new(
        name: "spaces",
        title: "Spaces",
        subtitle: "Profiles and appearance",
        searchTerms: "profile name identity icon color appearance theme search cleanup isolation reorder browsing archive independence folder intensity text color light dark automatic preview",
        symbol: "square.grid.2x2.fill",
        color: OhmBlue,
        placement: SettingsSidebarPlacement.SpacePage);

    public static readonly SettingsDestination Sync = new(
        name: "sync",
        title: "Sync",
        subtitle: "iCloud setup and status",
        searchTerms: "iCloud CloudKit account upload download conflict status monitor diagnostics pending records",
        symbol: "arrow.triangle.2.circlepath.icloud.fill",
        color: Sky,
        placement: SettingsSidebarPlacement.Leading,
        supportedOn: platform => platform.SupportsCloudSync);

    public static readonly SettingsDestination Privacy = new(
        name: "privacy",
        title: "Privacy & Permissions",
        navigationTitle: "Privacy",
        subtitle: "Site access and data",
        searchTerms: "camera microphone site access history cookies data website cache clear browsing",
        symbol: "hand.raised.fill",
        color: Coral,
        placement: SettingsSidebarPlacement.Leading,
        page: new PrivacySettingsPage());

    public static readonly SettingsDestination AdBlocking = new(
        name: "adBlocking",
        title: "Ad Blocking",
        subtitle: "Filter lists, your rules and sites",
        searchTerms: "ads trackers content blocking filter lists subscribe EasyList uBlock AdGuard my filters custom rules block element cookie notices strict balanced",
        symbol: "shield.fill",
        color: Sage,
        placement: SettingsSidebarPlacement.Leading,
        requiredCapability: EngineCapability.ContentBlocking,
        page: new AdBlockingSettingsPage());

    public static readonly SettingsDestination Passwords = new(
        name: "passwords",
        title: "Autofill",
        subtitle: "Passwords, codes, addresses and cards",
        searchTerms: "passwords credentials autofill iCloud Keychain passkeys synchronization one-time codes authenticator two-factor addresses payment cards credit",
        symbol: "key.fill",
        color: Butter,
        placement: SettingsSidebarPlacement.Leading,
        supportedOn: platform => platform.SupportsAutofill,
        supportsNativeLoginDevelopment: true);

    public static readonly SettingsDestination Extensions = new(
        name: "extensions",
        title: "Extensions",
        subtitle: "Space extensions and permissions",
        searchTerms: "extensions permissions Chromium Chrome Web Store install copies Spaces",
        symbol: "puzzlepiece.extension.fill",
        color: Sky,
        placement: SettingsSidebarPlacement.SpacePage,
        requiredCapability: EngineCapability.Extensions);

    public static readonly SettingsDestination Agents = new(
        name: "agents",
        title: "Agents",
        subtitle: "Coding agents and scripts",
        searchTerms: "agents AI MCP model context protocol coding agents scripts automation Claude Codex Cursor command line terminal",
        symbol: "sparkles",
        color: Butter,
        placement: SettingsSidebarPlacement.Trailing,
        supportedOn: platform => platform.OffersAgents);

    public static readonly SettingsDestination Advanced = new(
        name: "advanced",
        title: "Advanced",
        subtitle: "Import, export, and runtime",
        searchTerms: "import export backup portability data records",
        symbol: "switch.2",
        color: Coral,
        placement: SettingsSidebarPlacement.Trailing,
        page: new AdvancedSettingsPage());

    public static readonly SettingsDestination FeatureFlags = new(
        name: "featureFlags",
        title: "Feature Flags",
        subtitle: "Engine experiments",
        searchTerms: "WebKit Chromium experimental preview testable developer stable runtime flags features",
        symbol: "flag.2.crossed.fill",
        color: Coral,
        placement: SettingsSidebarPlacement.Subpage,
        parent: Advanced,
        requiredCapability: EngineCapability.FeatureFlags,
        supportedOn: platform => platform.SupportsFeatureFlags,
        page: new FeatureFlagsSettingsPage());

    public static readonly SettingsDestination About = new(
        name: "about",
        title: "About",
        subtitle: "Version, updates, and support",
        searchTerms: "version build updates changelog what's new feedback GitHub discussions issues roadmap support community",
        symbol: "info.circle.fill",
        color: Sky,
        placement: SettingsSidebarPlacement.Trailing,
        page: new AboutSettingsPage());

    /// Appearance's fine tuning, the fills, borders and highlights most people
    /// leave as they are, on a page of its own that Appearance opens.
    public static readonly SettingsDestination MoreCustomization = new(
        name: "moreCustomization",
        title: "More Customization",
        subtitle: "Fills, borders and highlights",
        searchTerms: "fine tune window border material color dim sidebar hover area stretch pins color borders accent outline selected tab opacity tint glow hover fill address field folder group highlights",
        symbol: "slider.horizontal.3",
        color: Coral,
        placement: SettingsSidebarPlacement.Subpage,
        parent: LookAndFeel,
        page: new MoreCustomizationSettingsPage());

    /// Ohm's Ask: its providers, models and effort, the folder a thread works
    /// in, and the Mac an iPhone or iPad asks.
    public static readonly SettingsDestination Ask = new(
        name: "ask",
        title: "Agents",
        subtitle: "Providers, models and projects",
        searchTerms: "Agents Ohm Agent Ask AI assistant chat Claude Codex model effort provider API key project folder workspace Mac approvals memory routines",
        symbol: "bubble.left.and.text.bubble.right.fill",
        color: Sky,
        placement: SettingsSidebarPlacement.Trailing,
        supportedOn: platform => platform.OffersAsk);

    /// Sync, and the devices this one is linked with: connecting an iPhone,
    /// iPad or another Mac, what each may do, and whether others can connect.
    public static readonly SettingsDestination Devices = new(
        name: "devices",
        title: "Devices",
        subtitle: "Sync and linked devices",
        searchTerms: "sync iCloud iPhone iPad Mac link connect invite pair access tabs Ask remove nearby",
        symbol: "laptopcomputer.and.iphone",
        color: Sage,
        placement: SettingsSidebarPlacement.Trailing,
        supportedOn: platform => platform.OffersAsk);

    /// Ohm's Memory: what Ask remembers across threads, the routines it has
    /// learned, and how to review, edit or forget them.
    public static readonly SettingsDestination Memory = new(
        name: "memory",
        title: "Memory",
        subtitle: "What Agents remember",
        searchTerms: "Memory remember recall forget facts preferences routines learned history Agents Ask AI personal context review edit delete clear",
        symbol: "brain.head.profile.fill",
        color: Butter,
        placement: SettingsSidebarPlacement.Trailing,
        supportedOn: platform => platform.OffersAsk);

    /// Every destination, in sidebar catalog order (with `FeatureFlags`
    /// declared after its parent `Advanced`), then those added since, as
    /// `All` only grows at its end.
    public static IReadOnlyList<SettingsDestination> All { get; } = [
        General, Tabs, Search, LookAndFeel, Links, Engines, Shortcuts, Spaces, Sync, Privacy, AdBlocking, Passwords,
        Extensions, Agents, Advanced, FeatureFlags, About, MoreCustomization, Ask, Devices, Memory
    ];

    #endregion

    #region Variables

    /// The shipped identifier spelling; accessibility identifiers derive from it.
    public string Name { get; }

    /// The shipped accessibility identifier for the destination's sidebar row.
    public string AccessibilityIdentifier => $"settings-{Name}";

    /// The shipped accessibility identifier for the destination's settings form.
    public string FormAccessibilityIdentifier => $"settings-form-{Name}";

    /// The destination's full page title.
    [Localized]
    public string Title { get; }

    /// The title shown in compact navigation rows where `Title` would wrap.
    [Localized]
    public string NavigationTitle { get; }

    /// Short description of the destination's settings.
    [Localized]
    public string Subtitle { get; }

    /// Additional localized search vocabulary that supplements the visible labels.
    [Localized]
    public string SearchTerms { get; }

    /// The SF Symbol shown for this destination.
    public string Symbol { get; }

    /// The brand color that fills the destination's tile or tints its glyph.
    public BrandColor Color { get; }

    /// Where the destination sits in the Settings sidebar.
    public SettingsSidebarPlacement Placement { get; }

    /// The destination whose page opens this subpage, or null for top-level destinations.
    public SettingsDestination? Parent { get; }

    /// The engine capability the destination's whole subject depends on, or null.
    public EngineCapability? RequiredCapability { get; }

    private readonly Func<DevicePlatform, bool> supportedOn;
    private readonly bool supportsNativeLoginDevelopment;

    /// The page the core describes for the destination, or null where the
    /// platform still draws the page itself.
    private readonly SettingsPageDescription? page;

    #endregion

    #region Constructors

    private SettingsDestination(string name, string title, string subtitle, string searchTerms, string symbol,
        BrandColor color, SettingsSidebarPlacement placement, string? navigationTitle = null,
        SettingsDestination? parent = null, EngineCapability? requiredCapability = null,
        Func<DevicePlatform, bool>? supportedOn = null, SettingsPageDescription? page = null,
        bool supportsNativeLoginDevelopment = false) {
        Name = name;
        Title = title;
        NavigationTitle = navigationTitle ?? title;
        Subtitle = subtitle;
        SearchTerms = searchTerms;
        Symbol = symbol;
        Color = color;
        Placement = placement;
        Parent = parent;
        RequiredCapability = requiredCapability;
        this.supportedOn = supportedOn ?? (_ => true);
        this.supportsNativeLoginDevelopment = supportsNativeLoginDevelopment;
        this.page = page;
    }

    #endregion

    #region Actions - Lookup

    public static SettingsDestination? Named(string? name) =>
        All.FirstOrDefault(destination => destination.Name == name);

    /// Whether `platform` supports this destination, by its capabilities.
    public bool SupportsPlatform(DevicePlatform platform) {
        ArgumentNullException.ThrowIfNull(platform);
        return supportedOn(platform);
    }

    /// Whether an engine roster supporting `supports` offers this destination.
    public bool IsOffered(Func<EngineCapability, bool> supports) {
        ArgumentNullException.ThrowIfNull(supports);
        return RequiredCapability is not { } required || supports(required);
    }

    /// Whether `platform` and an engine roster supporting `supports` offer this
    /// destination.
    public bool IsOffered(DevicePlatform platform, Func<EngineCapability, bool> supports) {
        ArgumentNullException.ThrowIfNull(platform);
        return supportedOn(platform) && IsOffered(supports);
    }

    /// Includes the isolated native password manager while Windows Autofill stays disabled.
    internal bool IsOffered(DevicePlatform platform, Func<EngineCapability, bool> supports, bool nativeLoginDevelopment) =>
        (supportedOn(platform) || (supportsNativeLoginDevelopment && nativeLoginDevelopment)) && IsOffered(supports);

    #endregion

    #region Actions - Page

    /// The destination's page as `context` shows it. Asking for a destination
    /// whose page the core does not describe yet is a programming error: a
    /// platform asks only for the pages it draws from the core.
    internal SettingsPageContentAnswer Content(SettingsPageContext context) {
        ArgumentNullException.ThrowIfNull(context);
        if (page is null) throw new InvalidOperationException($"The core does not describe the {Name} Settings page.");
        return new(new SettingsDestinationTitleText(this), page.Offered(context));
    }

    #endregion
}
