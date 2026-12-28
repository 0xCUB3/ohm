namespace OhmKernel.Contracts;

/// The note under a group of Settings rows, spelled as the Mac spells it, and
/// the platforms whose group reads it, where the words differ by platform.
/// A footnote travels as its index in `All`, so `All` is append-only.
public sealed class SettingsFootnote {
    #region Static Variables

    public static readonly SettingsFootnote SpellingAppliesAfterRestart = new(name: "spellingAppliesAfterRestart",
        text: "Spelling changes apply after Ohm restarts.", platforms: DevicePlatform.All);

    public static readonly SettingsFootnote LocalPages = new(name: "localPages",
        text: "Local pages are localhost, private network addresses, .local, .test and files.", platforms: DevicePlatform.All);

    /// Where the Mac downloads the languages pages translate between.
    public static readonly SettingsFootnote TranslationLanguagesInSystemSettings = new(name: "translationLanguagesInSystemSettings",
        text: "Add languages in System Settings › General › Language & Region.", platforms: [DevicePlatform.Desktop]);

    /// Where iPhone and iPad download the languages pages translate between.
    public static readonly SettingsFootnote TranslationLanguagesInTranslateApp = new(name: "translationLanguagesInTranslateApp",
        text: "Download languages in the Translate app.", platforms: [DevicePlatform.Mobile]);

    /// What the keys do to a clicked link on the Mac, where a link can also be
    /// dragged into Peek.
    public static readonly SettingsFootnote PeekClicksAndDrags = new(name: "peekClicksAndDrags",
        text: "Command-click opens a new tab, or Option-click when Command opens Peek. Hold Option to drag the link itself.",
        platforms: [DevicePlatform.Desktop]);

    /// What the keys do to a clicked link on iPhone and iPad.
    public static readonly SettingsFootnote PeekClicks = new(name: "peekClicks",
        text: "Command-click opens a new tab, or Option-click when Command opens Peek.", platforms: [DevicePlatform.Mobile]);

    /// What the keys do to a clicked link on Windows, whose engine reads Ctrl
    /// where the Mac reads Command and Alt where it reads Option.
    public static readonly SettingsFootnote PeekClicksWithCtrl = new(name: "peekClicksWithCtrl",
        text: "Ctrl-click opens a new tab, or Alt-click when Ctrl opens Peek.", platforms: [DevicePlatform.Windows]);

    public static readonly SettingsFootnote LinkRoutes = new(name: "linkRoutes",
        text: "The first matching route wins. Internal routing covers the palette and Chromium link clicks.",
        platforms: DevicePlatform.All);

    /// Under About's support links, each of which opens a public GitHub page.
    public static readonly SettingsFootnote GitHubIsPublic = new(name: "gitHubIsPublic",
        text: "GitHub issues are public. Leave out private details.", platforms: DevicePlatform.All);

    public static readonly SettingsFootnote DataPortabilityExclusions = new(name: "dataPortabilityExclusions",
        text: "Exports never include passwords, cookies, website data or extensions.", platforms: DevicePlatform.All);

    public static readonly SettingsFootnote DefaultSearchPerDevice = new(name: "defaultSearchPerDevice",
        text: "Each device keeps its own default search. Search suggestions send what you type to the search engine.",
        platforms: DevicePlatform.All);

    /// How the palette's sections move on the Mac, iPhone and iPad, by dragging a row.
    public static readonly SettingsFootnote DragsPaletteSections = new(name: "dragsPaletteSections", text: "Drag to change the order.",
        platforms: [DevicePlatform.Desktop, DevicePlatform.Mobile]);

    /// How the palette's sections move on Windows, by the arrows on each row.
    public static readonly SettingsFootnote MovesPaletteSectionsWithArrows = new(name: "movesPaletteSectionsWithArrows",
        text: "Use the arrows to change the order.", platforms: [DevicePlatform.Windows]);

    public static readonly SettingsFootnote LearnedChoicesStay = new(name: "learnedChoicesStay", text: "Learned choices stay on this device.",
        platforms: DevicePlatform.All);

    public static readonly SettingsFootnote CustomFilterListsSubscribe = new(name: "customFilterListsSubscribe",
        text: "Subscribe to any list by its address. It updates with the built-in lists.", platforms: DevicePlatform.All);

    /// How My Filters explains its syntax on Apple platforms, which offer Hide Elements.
    public static readonly SettingsFootnote CustomFiltersWithBlockElement = new(name: "customFiltersWithBlockElement",
        text: "One rule per line, as filter lists write them. Hide Elements adds its rules here.",
        platforms: [DevicePlatform.Desktop, DevicePlatform.Mobile]);

    /// How My Filters explains its syntax on Windows, which does not offer Hide Elements.
    public static readonly SettingsFootnote CustomFiltersPlain = new(name: "customFiltersPlain",
        text: "One rule per line, as filter lists write them.", platforms: [DevicePlatform.Windows]);

    /// Where Apple platforms turn blocking off for a site.
    public static readonly SettingsFootnote BlockingSitesFromPageMenu = new(name: "blockingSitesFromPageMenu",
        text: "Turn blocking off for a site from its page menu. Sites paused in a locked Space stay on this device.",
        platforms: [DevicePlatform.Desktop, DevicePlatform.Mobile]);

    /// Where Windows turns blocking off for a site.
    public static readonly SettingsFootnote BlockingSitesFromSiteControls = new(name: "blockingSitesFromSiteControls",
        text: "Turn blocking off for a site from its Site Controls. Sites paused in a locked Space stay on this device.",
        platforms: [DevicePlatform.Windows]);

    /// What Super Copy does, under the Address field group that offers it.
    public static readonly SettingsFootnote SuperCopy = new(name: "superCopy",
        text: "With Super Copy, copying or sharing a link leaves out its trackers, using AdGuard's URL Tracking filter. Copying the selected address keeps everything.",
        platforms: DevicePlatform.All);

    /// That Appearance's choices are this device's alone, under Reset All.
    public static readonly SettingsFootnote LookAndFeelStaysOnDevice = new(name: "lookAndFeelStaysOnDevice",
        text: "Applies to every Space on this device. Doesn’t sync.", platforms: DevicePlatform.All);

    /// What search suggestions send, under a Space's Browsing group, as `BrowserSpaceBrowsingSection` notes it.
    public static readonly SettingsFootnote SearchSuggestionsSendTyping = new(name: "searchSuggestionsSendTyping",
        text: "Search suggestions send what you type to the search engine.", platforms: DevicePlatform.All);

    /// That download records go but files stay, under a Space's Keep group.
    public static readonly SettingsFootnote DownloadRecordsStay = new(name: "downloadRecordsStay",
        text: "Removing download records doesn’t delete the files.", platforms: DevicePlatform.All);

    /// When a locked Space locks again, under its Lock group.
    public static readonly SettingsFootnote LocksInBackground = new(name: "locksInBackground",
        text: "Locks again when Ohm goes to the background.", platforms: DevicePlatform.All);

    /// That privacy is each Space's own, under the Privacy page's Spaces.
    public static readonly SettingsFootnote EachSpaceKeepsPrivacy = new(name: "eachSpaceKeepsPrivacy",
        text: "Each Space keeps its own history and site permissions.", platforms: DevicePlatform.All);

    public static IReadOnlyList<SettingsFootnote> All { get; } = [
        SpellingAppliesAfterRestart, LocalPages, TranslationLanguagesInSystemSettings, TranslationLanguagesInTranslateApp,
        PeekClicksAndDrags, PeekClicks, PeekClicksWithCtrl, LinkRoutes, GitHubIsPublic, DataPortabilityExclusions,
        DefaultSearchPerDevice, DragsPaletteSections, MovesPaletteSectionsWithArrows, LearnedChoicesStay,
        CustomFilterListsSubscribe, CustomFiltersWithBlockElement, CustomFiltersPlain,
        BlockingSitesFromPageMenu, BlockingSitesFromSiteControls, SuperCopy, LookAndFeelStaysOnDevice,
        SearchSuggestionsSendTyping, DownloadRecordsStay, LocksInBackground, EachSpaceKeepsPrivacy
    ];

    #endregion

    #region Variables

    public string Name { get; }

    /// The note's words.
    [Localized]
    public string Text { get; }

    /// The platforms whose group reads the note.
    private readonly IReadOnlyList<DevicePlatform> platforms;

    #endregion

    #region Constructors

    private SettingsFootnote(string name, string text, IReadOnlyList<DevicePlatform> platforms) {
        Name = name;
        Text = text;
        this.platforms = platforms;
    }

    #endregion

    #region Actions - Lookup

    public static SettingsFootnote? Named(string? name) => All.FirstOrDefault(footnote => footnote.Name == name);

    /// Whether a group on `platform` reads the note.
    internal bool ReadsOn(DevicePlatform platform) => platforms.Contains(platform);

    #endregion
}
