using static OhmKernel.Contracts.ShortcutModifiers;

namespace OhmKernel.Contracts;

public sealed partial class ShortcutCommand {
    #region Static Variables

    public static readonly ShortcutCommand ToggleSidebar = new(Kinds.ToggleSidebar, name: "toggleSidebar",
        ShortcutSection.View, title: "Show or Hide Sidebar", symbol: "sidebar.leading",
        shortcuts: Everywhere(Character("s", Command)), menuTitle: "Toggle Sidebar", paletteRest: 5,
        whenPageUsesKeys: ShortcutPreference.UseBoth,
        perform: run => run.Request(new ToggleSidebar()));

    public static readonly ShortcutCommand ToggleReaderFocus = new(Kinds.ToggleReaderFocus, name: "toggleReaderFocus",
        ShortcutSection.View, title: "Reader Focus", symbol: "text.alignleft",
        shortcuts: [new(DevicePlatform.Desktop, Character("r", Command | Control), YieldsToOverrides: true)],
        searchTerms: "reader focus distraction free hide chrome zen",
        whenPageUsesKeys: ShortcutPreference.PreferOhm, offersInPalette: false,
        supportedOn: platform => platform == DevicePlatform.Desktop,
        perform: _ => { });

    // Ctrl+Y is Redo on Windows, which shows history on Ctrl+H.
    public static readonly ShortcutCommand ShowHistory = new(Kinds.ShowHistory, name: "showHistory", ShortcutSection.View,
        title: "Show History", symbol: "clock", shortcuts: ElseOnWindows(Character("y", Command), Character("h", Command)),
        searchTerms: "visited pages history", paletteRest: 3, whenPageUsesKeys: ShortcutPreference.UseBoth,
        perform: run => run.Request(new ToggleUtility(UtilitySurface.History)));

    public static readonly ShortcutCommand ShowArchive = new(Kinds.ShowArchive, name: "showArchive", ShortcutSection.View,
        title: "Show Archive", symbol: "archivebox", searchTerms: "closed tabs archive", availableWhen: ShowingSpace,
        perform: run => run.Request(new ToggleUtility(UtilitySurface.Archive)));

    public static readonly ShortcutCommand ShowDownloads = new(Kinds.ShowDownloads, name: "showDownloads",
        ShortcutSection.View, title: "Show Downloads", symbol: "arrow.down.circle",
        shortcuts: ElseOnWindows(Character("j", Command | Shift), Character("j", Command)),
        searchTerms: "download files transfers", paletteRest: 4, whenPageUsesKeys: ShortcutPreference.UseBoth,
        perform: run => {
            if (run.SupportsEngineCapability(EngineCapability.Downloads))
                run.Request(new ToggleUtility(UtilitySurface.Downloads));
        });

    // The stored name is the one this command shipped with. Windows inspects
    // pages with F12, as its browsers do.
    public static readonly ShortcutCommand ShowWebInspector = new(Kinds.ShowWebInspector, name: "webInspectorInstructions",
        ShortcutSection.View, title: "Show Web Inspector", symbol: "hammer",
        shortcuts: ElseOnWindows(Character("i", Command | Option), Special(ShortcutSpecialKey.F12, ShortcutModifiers.None)),
        searchTerms: "developer tools inspect element webkit safari", whenPageUsesKeys: ShortcutPreference.UseBoth,
        supportedOn: platform => platform.SupportsDeveloperTools, actsOnPage: true,
        availableWhen: (_, page) => page?.HasDocument ?? true,
        perform: run => {
            if (run.ShownPage is { HasDocument: true } page && page.Supports(EngineCapability.Inspector))
                run.Request(new ShowWebInspector(page.Id));
        });

    public static readonly ShortcutCommand ToggleDeveloperToolbar = new(Kinds.ToggleDeveloperToolbar,
        name: "toggleDeveloperToolbar", ShortcutSection.View, title: "Show or Hide Developer Toolbar",
        symbol: "macbook.and.iphone", shortcuts: ElseOnWindows(Character("i", Command | Shift), Character("m", Command | Shift)),
        searchTerms: "developer toolbar viewport preview responsive custom size", menuTitle: "Show Developer Toolbar",
        whenPageUsesKeys: ShortcutPreference.UseBoth,
        supportedOn: platform => platform.SupportsDeveloperToolbar,
        actsOnPage: true,
        pageToggle: (platform, facts, page) => {
            if (facts is null) return null;
            bool canShow = facts.HasDocument || (platform.Pages.SupportsFailureCapture && page?.Live.Failure is not null);
            return new(facts.IsDeveloperModeEnabled ? "Hide Developer Toolbar" : "Show Developer Toolbar",
                "macbook.and.iphone", facts.IsDeveloperModeEnabled, canShow);
        },
        perform: run => {
            if (run.ShownPage is { } page) run.Request(new ToggleDeveloperToolbar(page.Id));
        });

    public static readonly ShortcutCommand ToggleTranslationToolbar = new(Kinds.ToggleTranslationToolbar,
        name: "toggleTranslationToolbar", ShortcutSection.View, title: "Show or Hide Translation Toolbar", symbol: "translate",
        shortcuts: Everywhere(Character("l", Command | Shift)), searchTerms: "translate translation language toolbar show hide",
        menuTitle: "Show Translation Toolbar", requiredCapability: EngineCapability.Translation,
        whenPageUsesKeys: ShortcutPreference.UseBoth, actsOnPage: true,
        availableWhen: (_, page) => page is null || (page.HasDocument && !page.IsReaderModeActive),
        perform: run => {
            if (run.ShownPage is { HasDocument: true } page && page.Supports(EngineCapability.Translation)
                && run.PageAllows(facts => !facts.IsReaderModeActive)) {
                run.Request(new ToggleTranslationToolbar());
            }
        });

    // Closes every open folder of the shown Space, however deep. It came after
    // people could customize, so it waits for the keys a person chooses.
    public static readonly ShortcutCommand CollapseAllFolders = new(Kinds.CollapseAllFolders, name: "collapseAllFolders",
        ShortcutSection.View, title: "Collapse All Folders", symbol: "rectangle.compress.vertical",
        searchTerms: "close fold folders sidebar tidy", availableWhen: (facts, _) => facts.HasOpenFolder,
        perform: run => {
            if (run.ShownSpace is { } space) run.TryCommit(new CollapseAllFolders(run.WorkspaceId, space.Id));
        });

    #endregion
}
