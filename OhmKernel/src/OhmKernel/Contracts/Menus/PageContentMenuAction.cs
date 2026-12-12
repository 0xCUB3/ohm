using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A row Ohm puts in a page's context menu around its engine's own, as the
/// Mac's `BrowserPageContextMenuAction` lists them: opening the link under the
/// pointer in Peek, in a split with the page's tab or, from a page without a
/// tab, in a Quick Window; searching for the selected text with the Space's
/// engine; and, after the engine's rows, blocking the element. Each is offered
/// only while it can run, never dimmed. `All` is append-only, since a row
/// travels as its index.
public sealed class PageContentMenuAction {
    #region Static Variables

    public static readonly PageContentMenuAction Peek = new(name: "peek", symbol: "rectangle.on.rectangle", isTrailing: false,
        title: _ => MenuLabel.OpenLinkInPeek.Plain(),
        offers: subject => subject.Link is not null && subject.Space is not null,
        perform: (subject, turn) => turn.Request(new OpenLinkInPeek(subject.Page.Id, subject.Link!)));

    /// Opens the link as a new tab in a split with the page's tab, while the
    /// session would take it.
    public static readonly PageContentMenuAction SplitView = new(name: "splitView", symbol: "rectangle.split.2x1",
        isTrailing: false, title: _ => MenuLabel.OpenLinkInSplitView.Plain(), offers: subject => subject.CanSplit,
        perform: (subject, turn) => turn.TryCommit(new OpenLinkInSplit(subject.Space!.WorkspaceId, subject.WindowId!.Value,
            subject.Space.Space.Id, turn.App.Ids.Next(), subject.Page.TabId!.Value, subject.Link!), announces: true));

    /// Opens the link in a Quick Window of its own, in the page's Space, from
    /// a page without a tab, as a Quick Window or Peek shows, whose new-tab
    /// rows have no tab to open after.
    public static readonly PageContentMenuAction QuickWindow = new(name: "quickWindow", symbol: "macwindow.badge.plus",
        isTrailing: false, title: _ => MenuLabel.OpenLinkInNewQuickWindow.Plain(),
        offers: subject => subject.Link is not null && !subject.HasTab && subject.Platform.SupportsQuickWindows,
        perform: (subject, turn) => turn.Request(new OpenQuickWindow(subject.Page.SpaceId, subject.Link)));

    /// Searches for the selected text with the Space's engine, in a new tab
    /// after the page's, which the window shows.
    public static readonly PageContentMenuAction SearchSelection = new(name: "searchSelection", symbol: "magnifyingglass",
        isTrailing: false, title: subject => MenuLabel.SearchWith.WithName(subject.Search!.EngineTitle),
        offers: subject => subject.Search is not null,
        perform: (subject, turn) => turn.TryCommit(new OpenTab(subject.Space!.WorkspaceId, subject.WindowId!.Value,
            subject.Space.Space.Id, turn.App.Ids.Next(), new TabContent(subject.Search!.Url, View: null, Title: null),
            TabPlacement.Current, AfterTabId: subject.Page.TabId, Shows: true), announces: true));

    /// Starts the element picker on what the person right-clicked, to block
    /// it on the page's site from now on.
    public static readonly PageContentMenuAction BlockElement = new(name: "blockElement", symbol: "eye.slash", isTrailing: true,
        title: _ => MenuLabel.BlockElement.Plain(), offers: subject => subject.HasTab && subject.CanBlockElement,
        perform: (subject, turn) => turn.Request(new StartElementBlocking(subject.Page.Id, FromContextMenu: true)));

    /// Switches the device's continuous spelling preference for the next launch.
    public static readonly PageContentMenuAction CheckSpelling = new(name: "checkSpelling", symbol: "textformat.abc",
        isTrailing: true, title: _ => MenuLabel.CheckSpellingWhileTyping.Plain(),
        offers: subject => subject.SpellingPreferenceOwner is not null,
        perform: (subject, turn) => {
            if (subject.SpellingPreferenceOwner is not { } owner) return;
            turn.TryCommit(new SetAppPreferenceSwitch(owner.WorkspaceId, AppPreferenceSwitch.ChecksSpelling,
                !owner.Preferences(owner.Current).ChecksSpelling), announces: true);
        },
        isChecked: subject => subject.SpellingPreferenceOwner is { } owner && owner.Preferences(owner.Current).ChecksSpelling);

    public static IReadOnlyList<PageContentMenuAction> All { get; } = [
        Peek, SplitView, QuickWindow, SearchSelection, BlockElement, CheckSpelling
    ];

    #endregion

    #region Variables

    /// The row's stable name.
    public string Name { get; }

    /// The SF Symbol beside the row.
    public string Symbol { get; }

    /// Whether the row comes after the engine's rows, acting on the page
    /// rather than on a link or selection.
    public bool IsTrailing { get; }

    /// What the row is called for the menu it is in.
    private readonly Func<PageContentMenuSubject, MenuTitle> title;

    /// Whether the menu holds the row.
    private readonly Func<PageContentMenuSubject, bool> offers;

    /// The checked state for actions that show an on-or-off choice.
    private readonly Func<PageContentMenuSubject, bool>? isChecked;

    /// What choosing the row does, in the turn it was chosen in.
    private readonly Action<PageContentMenuSubject, MenuTurn> perform;

    #endregion

    #region Constructors

    private PageContentMenuAction(string name, string symbol, bool isTrailing, Func<PageContentMenuSubject, MenuTitle> title,
        Func<PageContentMenuSubject, bool> offers, Action<PageContentMenuSubject, MenuTurn> perform,
        Func<PageContentMenuSubject, bool>? isChecked = null) {
        Name = name;
        Symbol = symbol;
        IsTrailing = isTrailing;
        this.title = title;
        this.offers = offers;
        this.isChecked = isChecked;
        this.perform = perform;
    }

    #endregion

    #region Actions - Lookup

    public static PageContentMenuAction? Named(string? name) => All.FirstOrDefault(action => action.Name == name);

    #endregion

    #region Actions - Menus

    /// The row for `subject`, or null when its menu does not hold it.
    internal MenuRow? Row(PageContentMenuSubject subject) {
        if (!offers(subject)) return null;
        var name = title(subject);
        var icon = new SymbolMenuIcon(Symbol);
        var choice = new PageContentMenuChoice(subject.Page.Id, subject.Link, subject.Selection, this);
        return isChecked is null ? new MenuActionRow(name, icon, choice) : new MenuToggleRow(name, icon, choice, isChecked(subject));
    }

    /// Does what choosing the row asks, while the page still offers it for
    /// the same link and selection.
    internal void Run(PageContentMenuSubject subject, MenuTurn turn) {
        if (offers(subject)) perform(subject, turn);
    }

    #endregion
}
