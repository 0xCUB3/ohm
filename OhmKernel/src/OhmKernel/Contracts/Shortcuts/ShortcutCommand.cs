using System.Globalization;

using OhmKernel.Application;

namespace OhmKernel.Contracts;

#region Types

/// The presentation and live availability of a command that toggles page state.
internal sealed record CommandPageToggle(string ActionTitle, string Symbol, bool IsActive, bool CanRun);

#endregion

/// A browser command a person can reach from the menu bar, the launcher and
/// the shortcut settings list, and bind a key combination to.
///
/// A command carries everything that differs by command: its stored `Name`,
/// its section, its English title, search terms and symbol, its default keys
/// on each platform, which platform capability offers it, the engine
/// capability its whole feature needs, when a window and page can run it, what
/// performing it does, who answers its keys while a focused page uses them
/// too, and, for a numbered command, what it selects. Persisted shortcut
/// overrides are keyed by `Name`, so a name never changes. `All` is
/// append-only, and its order is the order the settings list shows within a
/// section. Each command sits in one group of one `ShortcutMenu`, which is
/// where the menu bar shows it.
public sealed partial class ShortcutCommand {
    #region Types

    /// Each platform performs a command with its own code until it adopts
    /// `PerformCommand`, so platform code can still dispatch on the kind.
    /// Every numbered command selects what the core's numbered-selection rule
    /// says, so they share one kind.
    public enum Kinds {
        NewWindow,
        NewBlankWindow,
        NewTab,
        NewQuickWindow,
        NewPrivateWindow,
        CloseTabOrWindow,
        CloseWindow,
        OpenLocation,
        Back,
        Forward,
        ReloadPage,
        StopLoading,
        ReloadFromOrigin,
        ToggleSelectedTabPinned,
        DuplicateTab,
        ReopenClosedTab,
        ClearOtherTabs,
        ArchiveTab,
        PreviousTab,
        NextTab,
        MostRecentTab,
        SelectNumbered,
        PreviousSpace,
        NextSpace,
        ToggleReaderMode,
        ToggleContentBlocking,
        FindInPage,
        ZoomIn,
        ZoomOut,
        ActualSize,
        CopyPageLink,
        CopyPageLinkAsMarkdown,
        SharePage,
        ExportPDF,
        SaveWebArchive,
        PrintPage,
        ToggleSidebar,
        ShowHistory,
        ShowArchive,
        ShowDownloads,
        ShowWebInspector,
        SplitWithNextTab,
        FocusNextSplitCard,
        FocusPreviousSplitCard,
        RemoveTabFromSplit,
        SeparateSplitTabs,
        MoveSplitCardLeft,
        MoveSplitCardRight,
        ToggleDeveloperToolbar,
        ToggleTranslationToolbar,
        OpenFile,
        FindNext,
        FindPrevious,
        CapturePage,
        MostRecentTabBackward,
        ClearSiteCookies,
        ClearSiteCache,
        ToggleSelectedTabSaved,
        BlockElement,
        ShowBlockedElements,
        OpenNextExtension,
        ClearAllTabs,
        CollapseAllFolders,
        CopyPageTitle,
        ShowPageQRCode,
        OpenPageInPrivateWindow,
        ReturnToSavedAddress,
        ToggleAskPanel,
        OpenAsk,
        AskAboutPage,
        ToggleCommandBar,
        ToggleReaderFocus,
        TogglePictureInPicture
    }

    #endregion

    #region Static Variables

    public static IReadOnlyList<ShortcutCommand> All { get; }

    #endregion

    #region Variables

    public Kinds Kind { get; }

    /// The spelling the device store keys the person's choice for the command by.
    public string Name { get; }

    public ShortcutSection Section { get; }

    /// What the settings list, the launcher and the menu bar call the command.
    /// A numbered command's title carries its number.
    [Localized(Argument = nameof(Number))]
    public string Title { get; }

    /// More words a search for the command should match, beyond its title and
    /// section.
    [Localized]
    public string? SearchTerms { get; }

    /// The menu bar's label when it differs from the title, such as one that
    /// ends in an ellipsis because the command asks for more.
    [Localized]
    public string? MenuTitle { get; }

    /// The SF Symbol shown beside the command.
    public string Symbol { get; }

    /// The engine capability the command's whole feature depends on. An engine
    /// without it never offers the command. Document actions an active page may
    /// lack, such as printing, stay offered and are dimmed by the page instead.
    public EngineCapability? RequiredCapability { get; }

    /// What a numbered command selects from, and the position it selects,
    /// counting from one. Both are null for every other command.
    public NumberedSelectionTarget? Selects { get; }

    public int? Number { get; }

    /// The default keys on each platform that has one.
    public IReadOnlyList<ShortcutDefault> DefaultShortcuts { get; }

    /// Where the command stands among the actions the palette offers before
    /// anything is typed, counting from one, or null when it waits to be typed.
    public int? PaletteRest { get; }

    /// The palette offers the command, in catalog order, wherever the
    /// platform performs it. The commands that open the palette itself leave
    /// it out, and so do the numbered ones: they are chords rather than
    /// something anyone searches for by name, and the palette lists the tabs
    /// themselves.
    public bool OffersInPalette { get; }

    /// Whether a menu that folds alternates shows the command in place of the
    /// one before it in its group while Option is held. Its keys are that
    /// command's with Option added, unless a person chose others.
    public bool IsOptionAlternate { get; }

    /// Whether the command always runs before a page with focus sees its keys,
    /// whatever a person prefers. Opening, closing and switching tabs and
    /// windows stay the browser's, as in other browsers, so no page can keep a
    /// person in it.
    public bool IsReservedFromPages { get; }

    /// Who answers the command's keys while a focused page uses them too,
    /// until a person chooses otherwise: Ohm for switching Spaces, Ohm on
    /// a second press for Ohm's own surfaces and pinning, and otherwise the
    /// page, as in other browsers, so a document editor that handles them runs
    /// its own Find or Save, and keys an editor presses again and again, such
    /// as indenting or zooming, stay the page's.
    public ShortcutPreference DefaultPreference { get; }

    /// Whether the command acts on a page, which a Quick Window or Peek in
    /// front shows too, so it runs on that page.
    public bool ActsOnPage { get; }

    /// Whether the command opens or puts away the command palette itself;
    /// every other command puts an open palette away before it runs.
    public bool ManagesPalette { get; }

    /// Whether the palette lists the command only while it can run, for
    /// commands that mean nothing until something else happens first.
    public bool WaitsInPaletteUntilAvailable { get; }

    /// Which way the command steps through recent tabs when a held key opens
    /// the switcher, or null for any other command.
    public AdjacentDirection? RecentTabDirection { get; }

    /// Which way the command steps through Spaces, or null for other commands.
    public AdjacentDirection? SpaceDirection { get; }

    /// Whether the command can run when no browser window is open or key.
    public bool RunsWithoutWindow { get; }

    /// Whether a platform offers the command, asked of its capabilities.
    private readonly Func<DevicePlatform, bool> supportedOn;

    /// Whether a window (and optional live page facts) can run the command now.
    private readonly Func<WindowCommandFacts, CommandPageFacts?, bool> availableWhen;

    private readonly Func<DevicePlatform, CommandPageFacts?, Page?, CommandPageToggle?>? pageToggle;

    /// Performs the command in one turn.
    private readonly Action<CommandExecution> perform;

    #endregion

    #region Constructors

    /// Builds `All` after every partial file's static command fields have
    /// initialized, preserving the append-only catalog order across sections.
    static ShortcutCommand() {
        All = [
            NewWindow, NewBlankWindow, NewTab, NewQuickWindow, NewPrivateWindow, CloseTabOrWindow, CloseWindow, OpenLocation,
            Back, Forward, ReloadPage, StopLoading, ReloadFromOrigin, ToggleSelectedTabPinned, DuplicateTab, ReopenClosedTab,
            ClearOtherTabs, ArchiveTab, PreviousTab, NextTab, MostRecentTab, SelectTab1, SelectTab2, SelectTab3, SelectTab4,
            SelectTab5, SelectTab6, SelectTab7, SelectTab8, SelectTab9, PreviousSpace, NextSpace, SelectSpace1, SelectSpace2,
            SelectSpace3, SelectSpace4, SelectSpace5, SelectSpace6, SelectSpace7, SelectSpace8, SelectSpace9, ToggleReaderMode,
            ToggleContentBlocking, BlockElement, ShowBlockedElements, FindInPage, ZoomIn, ZoomOut, ActualSize, CopyPageLink,
            CopyPageLinkAsMarkdown, SharePage, ExportPDF, SaveWebArchive, PrintPage, ToggleSidebar, ShowHistory, ShowArchive,
            ShowDownloads, ShowWebInspector, SplitWithNextTab, FocusNextSplitCard, FocusPreviousSplitCard, RemoveTabFromSplit,
            SeparateSplitTabs, MoveSplitCardLeft, MoveSplitCardRight, ToggleDeveloperToolbar, ToggleTranslationToolbar, OpenFile,
            FindNext, FindPrevious, CapturePage, MostRecentTabBackward, ClearSiteCookies, ClearSiteCache, ToggleSelectedTabSaved,
            OpenNextExtension, ClearAllTabs, CollapseAllFolders, CopyPageTitle, ShowPageQRCode, OpenPageInPrivateWindow,
            ReturnToSavedAddress, ToggleAskPanel, OpenAsk, AskAboutPage, ToggleCommandBar, ToggleReaderFocus,
            TogglePictureInPicture
        ];
    }

    private ShortcutCommand(Kinds kind, string name, ShortcutSection section, string title, string symbol,
        Action<CommandExecution> perform,
        IReadOnlyList<ShortcutDefault>? shortcuts = null, string? searchTerms = null, string? menuTitle = null,
        EngineCapability? requiredCapability = null, NumberedSelectionTarget? selects = null, int? number = null,
        int? paletteRest = null, bool offersInPalette = true,
        Func<DevicePlatform, bool>? supportedOn = null,
        Func<WindowCommandFacts, CommandPageFacts?, bool>? availableWhen = null,
        bool reservedFromPages = false, ShortcutPreference? whenPageUsesKeys = null, bool optionAlternate = false,
        bool actsOnPage = false, bool managesPalette = false, bool waitsInPaletteUntilAvailable = false,
        AdjacentDirection? recentTabDirection = null, bool runsWithoutWindow = false,
        Func<DevicePlatform, CommandPageFacts?, Page?, CommandPageToggle?>? pageToggle = null,
        AdjacentDirection? spaceDirection = null) {
        Kind = kind;
        Name = name;
        Section = section;
        Title = title;
        SearchTerms = searchTerms;
        MenuTitle = menuTitle;
        Symbol = symbol;
        RequiredCapability = requiredCapability;
        Selects = selects;
        Number = number;
        DefaultShortcuts = shortcuts ?? [];
        PaletteRest = paletteRest;
        OffersInPalette = offersInPalette;
        IsOptionAlternate = optionAlternate;
        IsReservedFromPages = reservedFromPages;
        DefaultPreference = reservedFromPages ? ShortcutPreference.PreferOhm : whenPageUsesKeys ?? ShortcutPreference.PreferWebsite;
        ActsOnPage = actsOnPage;
        ManagesPalette = managesPalette;
        WaitsInPaletteUntilAvailable = waitsInPaletteUntilAvailable;
        RecentTabDirection = recentTabDirection;
        SpaceDirection = spaceDirection;
        RunsWithoutWindow = runsWithoutWindow;
        this.supportedOn = supportedOn ?? (_ => true);
        this.availableWhen = availableWhen ?? ((_, _) => true);
        this.pageToggle = pageToggle;
        this.perform = perform;
    }

    #endregion

    #region Actions - Lookup

    public static ShortcutCommand? Named(string? name) => All.FirstOrDefault(command => command.Name == name);

    /// The command's default on `platform`, or null when it has none there.
    public ShortcutDefault? DefaultShortcut(DevicePlatform platform) =>
        DefaultShortcuts.FirstOrDefault(shortcut => shortcut.Platform == platform);

    /// Whether `platform` supports the command, by its capabilities.
    public bool SupportsPlatform(DevicePlatform platform) {
        ArgumentNullException.ThrowIfNull(platform);
        return supportedOn(platform);
    }

    /// Whether an engine that supports what `supports` names offers the
    /// command: it needs no capability, or its capability is supported.
    public bool IsOffered(Func<EngineCapability, bool> supports) => RequiredCapability is not { } required || supports(required);

    /// Whether `platform` and an engine supporting `supports` offer the command.
    public bool IsOffered(DevicePlatform platform, Func<EngineCapability, bool> supports) {
        ArgumentNullException.ThrowIfNull(platform);
        return supportedOn(platform) && IsOffered(supports);
    }

    /// Where a numbered command leads among `choices`, or null when there is
    /// nothing at its number or it selects nothing.
    public NumberedSelection? Selecting(NumberedChoices choices) =>
        Selects is { } target && Number is { } number && target.Choose(choices, number - 1) is { } choice
            ? new(this, target, choice.SpaceId, choice.TabId) : null;

    #endregion

    #region Actions - Availability

    /// Whether a window whose facts are `facts` can run the command now.
    public bool IsAvailable(WindowCommandFacts facts) => IsAvailable(facts, page: null);

    /// Whether a window whose facts are `facts` and live page facts are `page`
    /// can run the command now.
    public bool IsAvailable(WindowCommandFacts facts, CommandPageFacts? page) {
        ArgumentNullException.ThrowIfNull(facts);
        return availableWhen(facts, page);
    }

    /// The command's live toggle presentation, when the platform uses it.
    internal CommandPageToggle? PageToggle(DevicePlatform platform, CommandPageFacts? facts, Page? page) =>
        pageToggle?.Invoke(platform, facts, page);

    /// Runs the command within `execution`.
    internal void Perform(CommandExecution execution) => perform(execution);

    private static bool ShowingSpace(WindowCommandFacts facts, CommandPageFacts? _) => facts.ShowsSpace;

    private static bool ShowingWebPage(WindowCommandFacts facts, CommandPageFacts? page) =>
        page is not null ? page.HasDocument : facts.ShownTab?.Surface.ShowsPage == true;

    #endregion

    #region Actions - Catalog

    /// The Mac and iPad, which share one set of keys.
    private static IReadOnlyList<DevicePlatform> ApplePlatforms => [DevicePlatform.Desktop, DevicePlatform.Mobile];

    /// The same keys on every platform. Command is each platform's shortcut
    /// key, so most commands read the same on Windows.
    private static IReadOnlyList<ShortcutDefault> Everywhere(KeyCombination keys) =>
        [.. DevicePlatform.All.Select(platform => new ShortcutDefault(platform, keys, YieldsToOverrides: false))];

    /// `keys` on the Mac and iPad, and on Windows `windows`: the keys its
    /// browsers use for the command, or none where the Apple keys would be the
    /// system's there or would type a character on some keyboards.
    private static IReadOnlyList<ShortcutDefault> ElseOnWindows(KeyCombination keys, KeyCombination? windows) => [
        .. ApplePlatforms.Select(platform => new ShortcutDefault(platform, keys, YieldsToOverrides: false)),
        .. windows is null ? [] : new[] { new ShortcutDefault(DevicePlatform.Windows, windows, YieldsToOverrides: false) }
    ];

    private static KeyCombination Character(string character, ShortcutModifiers modifiers) => new(character, false, modifiers);

    private static KeyCombination Special(ShortcutSpecialKey key, ShortcutModifiers modifiers) => new(key.Name, true, modifiers);

    private static string Digit(int number) => number.ToString(CultureInfo.InvariantCulture);

    #endregion
}
