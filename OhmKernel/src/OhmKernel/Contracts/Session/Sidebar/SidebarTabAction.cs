using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The sidebar tab row's trailing control and middle-click action, as
/// BrowserSidebarTabTrailingControl and BrowserTabMiddleClickAction offer them.
public sealed class SidebarTabAction {
    #region Static Variables

    public static readonly SidebarTabAction Close = new(name: "close", "xmark", tooltip: null,
        SidebarChromeLabel.CloseNamedTab, offers: (tab, _, _) => !tab.Placement.IsDurable,
        showsButton: _ => true, takesMiddleClick: true,
        intent: (space, window, tab) => new CloseTab(space.WorkspaceId, window, space.Space.Id, tab.Id));

    public static readonly SidebarTabAction Unload = new(name: "unload", "minus", MenuLabel.UnloadTab,
        SidebarChromeLabel.UnloadNamedTab, offers: (tab, loaded, _) => tab.Placement.IsDurable && loaded,
        showsButton: tab => tab.Placement == TabPlacement.Saved, takesMiddleClick: true,
        intent: (space, window, tab) => new PutAwayTabs(space.WorkspaceId, window, space.Space.Id, [tab.Id]));

    public static readonly SidebarTabAction Delete = new(name: "delete", "xmark", MenuLabel.DeleteTab,
        SidebarChromeLabel.DeleteNamedTab,
        offers: (tab, loaded, preferences) => tab.Placement == TabPlacement.Saved && !loaded && !preferences.UnloadedSavedTabsStay,
        showsButton: _ => true, takesMiddleClick: false,
        intent: (space, window, tab) => new DeleteTab(space.WorkspaceId, window, space.Space.Id, tab.Id));

    public static IReadOnlyList<SidebarTabAction> All { get; } = [Close, Unload, Delete];

    #endregion

    #region Variables

    /// The action's wire name.
    public string Name { get; }

    /// The SF Symbol a row uses for the action.
    public string Symbol { get; }

    /// The button's help, when the Mac supplies it.
    public MenuLabel? Tooltip { get; }

    /// The button's accessible label, with the tab's displayed title as its argument.
    public SidebarChromeLabel AccessibleLabel { get; }

    private readonly Func<TabState, bool, AppPreferences, bool> offers;
    private readonly Func<TabState, bool> showsButton;
    private readonly bool takesMiddleClick;
    private readonly Func<MenuSpace, Guid, TabState, SessionIntent> intent;

    #endregion

    #region Constructors

    private SidebarTabAction(string name, string symbol, MenuLabel? tooltip, SidebarChromeLabel accessibleLabel,
        Func<TabState, bool, AppPreferences, bool> offers, Func<TabState, bool> showsButton, bool takesMiddleClick,
        Func<MenuSpace, Guid, TabState, SessionIntent> intent) {
        Name = name;
        Symbol = symbol;
        Tooltip = tooltip;
        AccessibleLabel = accessibleLabel;
        this.offers = offers;
        this.showsButton = showsButton;
        this.takesMiddleClick = takesMiddleClick;
        this.intent = intent;
    }

    #endregion

    #region Actions - Offering

    /// The action a tab offers given its residency and the app's preferences.
    internal static SidebarTabAction? Offered(TabState tab, bool loaded, AppPreferences preferences) =>
        All.FirstOrDefault(action => action.offers(tab, loaded, preferences));

    internal SidebarTabAction? Button(TabState tab) => showsButton(tab) ? this : null;

    internal SidebarTabAction? MiddleClick() => takesMiddleClick ? this : null;

    /// Rechecks the action against the current tab before applying it.
    internal void Run(MenuTurn turn, MenuSpace space, Guid windowId, TabState tab, bool loaded, bool middleClick) {
        if (!(middleClick ? takesMiddleClick : showsButton(tab))
            || !offers(tab, loaded, space.Workspace.Preferences(space.Session))) return;
        turn.TryCommit(intent(space, windowId, tab), announces: false);
    }

    #endregion
}
