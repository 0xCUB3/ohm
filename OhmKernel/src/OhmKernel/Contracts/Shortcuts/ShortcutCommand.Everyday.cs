using OhmKernel.Application;
using OhmKernel.Domain;

using static OhmKernel.Contracts.ShortcutModifiers;

namespace OhmKernel.Contracts;

public sealed partial class ShortcutCommand {
    #region Static Variables

    public static readonly ShortcutCommand NewWindow = new(Kinds.NewWindow, name: "newWindow", ShortcutSection.Everyday,
        title: "New Window", symbol: "macwindow.badge.plus", shortcuts: Everywhere(Character("n", Command)), paletteRest: 1,
        supportedOn: platform => platform.SupportsMultipleWindows, reservedFromPages: true, runsWithoutWindow: true,
        perform: run => run.Request(new OpenNormalWindow(run.ShownSpace?.Id, InitialUrl: null)));

    // The Mac moves the blank window one modifier up to make room for the Quick Window.
    public static readonly ShortcutCommand NewBlankWindow = new(Kinds.NewBlankWindow, name: "newBlankWindow",
        ShortcutSection.Everyday, title: "New Blank Window", symbol: "macwindow.badge.plus",
        shortcuts: [new(DevicePlatform.Desktop, Character("n", Command | Option | Shift), YieldsToOverrides: true)],
        searchTerms: "temporary disposable unsynced window",
        supportedOn: platform => platform.SupportsBlankWindows,
        availableWhen: (facts, _) => facts.ShowsSpace && !facts.IsPrivate, reservedFromPages: true,
        perform: run => {
            if (run.ShownSpace is { } space && !run.IsPrivate && !run.IsShownSpaceLocked)
                run.Request(new OpenBlankWindow(space.Id));
        });

    public static readonly ShortcutCommand NewTab = new(Kinds.NewTab, name: "newTab", ShortcutSection.Everyday,
        title: "New Tab", symbol: "plus.square", shortcuts: Everywhere(Character("t", Command)), offersInPalette: false,
        reservedFromPages: true, managesPalette: true,
        perform: run => run.Request(new OpenNewTabPalette()));

    public static readonly ShortcutCommand NewQuickWindow = new(Kinds.NewQuickWindow, name: "newQuickWindow",
        ShortcutSection.Everyday, title: "New Mini Window", symbol: "macwindow.badge.plus",
        shortcuts: [
            new(DevicePlatform.Desktop, Character("n", Command | Option), YieldsToOverrides: true),
            new(DevicePlatform.Mobile, Character("n", Command | Option), YieldsToOverrides: false)
        ],
        searchTerms: "little arc quick window lookup",
        supportedOn: platform => platform == DevicePlatform.Desktop || platform == DevicePlatform.Windows,
        availableWhen: ShowingSpace, reservedFromPages: true, runsWithoutWindow: true,
        perform: run => run.Request(new OpenQuickWindow(run.ShownSpace?.Id, InitialUrl: null)));

    public static readonly ShortcutCommand NewPrivateWindow = new(Kinds.NewPrivateWindow, name: "newPrivateWindow",
        ShortcutSection.Everyday, title: "New Private Window", symbol: "eyeglasses",
        shortcuts: Everywhere(Character("n", Command | Shift)), searchTerms: "incognito private browsing",
        supportedOn: platform => platform.SupportsPrivateWindows,
        reservedFromPages: true, runsWithoutWindow: true,
        perform: run => run.Request(new OpenPrivateWindow(InitialUrl: null)));

    public static readonly ShortcutCommand CloseTabOrWindow = new(Kinds.CloseTabOrWindow, name: "closeTabOrWindow",
        ShortcutSection.Everyday, title: "Close Current Tab or Window", symbol: "xmark.square",
        shortcuts: Everywhere(Character("w", Command)), searchTerms: "close archive current tab window",
        menuTitle: "Close Tab",
        reservedFromPages: true, managesPalette: true, runsWithoutWindow: true,
        perform: CloseShownTabOrWindow);

    public static readonly ShortcutCommand CloseWindow = new(Kinds.CloseWindow, name: "closeWindow", ShortcutSection.Everyday,
        title: "Close Window", symbol: "xmark.square", shortcuts: Everywhere(Character("w", Command | Shift)),
        reservedFromPages: true, runsWithoutWindow: true,
        perform: run => run.Request(new CloseHostWindow()));

    public static readonly ShortcutCommand OpenLocation = new(Kinds.OpenLocation, name: "openLocation",
        ShortcutSection.Everyday, title: "Open Location", symbol: "magnifyingglass",
        shortcuts: Everywhere(Character("l", Command)), searchTerms: "change current tab url address focus",
        offersInPalette: false, whenPageUsesKeys: ShortcutPreference.UseBoth, actsOnPage: true, managesPalette: true,
        runsWithoutWindow: true,
        perform: run => run.Request(new OpenLocationPalette(run.ShownTab?.Url ?? run.CommandPage?.Live.Url)));

    public static readonly ShortcutCommand ToggleCommandBar = new(Kinds.ToggleCommandBar, name: "toggleCommandBar",
        ShortcutSection.Everyday, title: "Command Bar", symbol: "magnifyingglass",
        shortcuts: [new(DevicePlatform.Desktop, Character("k", Command), YieldsToOverrides: true)],
        searchTerms: "command palette bar search ask quick switch", offersInPalette: false,
        whenPageUsesKeys: ShortcutPreference.PreferOhm, managesPalette: true,
        perform: run => run.Request(new OpenLocationPalette(null)));

    // Windows goes back and forward with Alt and an arrow, as its browsers do.
    public static readonly ShortcutCommand Back = new(Kinds.Back, name: "back", ShortcutSection.Everyday, title: "Back",
        symbol: "chevron.left",
        shortcuts: ElseOnWindows(Character("[", Command), Special(ShortcutSpecialKey.LeftArrow, Option)),
        actsOnPage: true,
        perform: PageHistoryDirection.Back.Step);

    public static readonly ShortcutCommand Forward = new(Kinds.Forward, name: "forward", ShortcutSection.Everyday,
        title: "Forward", symbol: "chevron.right",
        shortcuts: ElseOnWindows(Character("]", Command), Special(ShortcutSpecialKey.RightArrow, Option)),
        actsOnPage: true,
        perform: PageHistoryDirection.Forward.Step);

    public static readonly ShortcutCommand ReloadPage = new(Kinds.ReloadPage, name: "reloadPage", ShortcutSection.Everyday,
        title: "Reload Page", symbol: "arrow.clockwise", shortcuts: Everywhere(Character("r", Command)),
        availableWhen: ShowingWebPage, actsOnPage: true,
        perform: run => {
            if (run.CommandPageId is { } pageId) run.Request(new ReloadHostPage(pageId));
        });

    public static readonly ShortcutCommand StopLoading = new(Kinds.StopLoading, name: "stopLoading", ShortcutSection.Everyday,
        title: "Stop Loading", symbol: "xmark.circle", shortcuts: Everywhere(Character(".", Command)),
        actsOnPage: true,
        perform: run => {
            if (run.CommandPage is { Live.IsLoading: true } page) run.Request(new StopHostPage(page.Id));
        });

    public static readonly ShortcutCommand ReloadFromOrigin = new(Kinds.ReloadFromOrigin, name: "reloadFromOrigin",
        ShortcutSection.Everyday, title: "Reload from Origin", symbol: "arrow.clockwise",
        shortcuts: Everywhere(Character("r", Command | Shift)), availableWhen: ShowingWebPage, actsOnPage: true,
        perform: run => {
            if (run.CommandPageId is { } pageId) run.Request(new ReloadHostPageFromOrigin(pageId));
        });

    public static readonly ShortcutCommand OpenFile = new(Kinds.OpenFile, name: "openFile", ShortcutSection.Everyday,
        title: "Open File", symbol: "folder", searchTerms: "open local file document html pdf archive webarchive mhtml",
        menuTitle: "Open File…", supportedOn: platform => platform.SupportsLocalFiles, availableWhen: ShowingSpace,
        perform: run => {
            if (run.ShownSpace is not null && run.SupportsEngineCapability(EngineCapability.LocalFiles))
                run.Request(new OpenLocalFile());
        });

    #endregion

    #region Actions - Everyday

    /// Closes the shown tab as its section closes one, or requests
    /// `CloseHostWindow` when `TabDismissalAction` says only the window is left
    /// or no Space or tab is shown.
    private static void CloseShownTabOrWindow(CommandExecution run) {
        if (run.Window is not { } window || run.Workspace is not { } workspace || run.ShownSpace is not { } space
            || run.ShownTab is not { } tab
            || TabDismissalAction.Of(tab.Placement, tab.IsStartPage, space.Tabs.Count).ClosesWindow) {
            run.Request(new CloseHostWindow());
            return;
        }
        run.TryCommit(new CloseTab(workspace.WorkspaceId, window.Id, space.Id, tab.Id));
    }

    #endregion
}
