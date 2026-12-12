using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// A row of the menu of a window's sidebar selection, as the Mac's
/// `BrowserTabBatchMenu` offers it: its label and symbol, whether it destroys
/// what it acts on, when the picks offer it, when it can run, what choosing
/// it does, and what the selection holds afterwards. A row that commits an
/// intent is enabled exactly when the session would take it, and a refusal
/// is announced, as the Mac shows it in the selection's message. `All` is
/// append-only, since a row travels as its index.
public sealed partial class SelectionMenuAction {
    #region Static Variables

    public static IReadOnlyList<SelectionMenuAction> All { get; }

    #endregion

    #region Variables

    /// The row's stable name.
    public string Name { get; }

    /// What the row is called, counting the picked tabs where it counts them.
    public MenuLabel Label { get; }

    /// The SF Symbol beside the row.
    public string Symbol { get; }

    /// Whether choosing the row destroys what it acts on.
    public bool IsDestructive { get; }

    /// Whether the selection's menu holds the row.
    private readonly Func<SelectionMenuSubject, bool> offers;

    /// Whether the keyboard can run this action on a selection the menu omits it for.
    private readonly bool hasShortcut;

    /// Whether the row can run now.
    private readonly Func<SelectionMenuSubject, bool> allows;

    /// What choosing the row does, in the turn it was chosen in.
    private readonly Action<SelectionMenuSubject, MenuTurn> perform;

    #endregion

    #region Constructors

    /// Builds `All` once every partial file's rows have initialized, in the
    /// order the rows were added.
    static SelectionMenuAction() {
        All = [
            CopyLinks, Unpin, Pin, Unsave, Save, MoveToCurrentTabs, MoveToSavedTabs, NewGroup, NewCurrentTabsFolder,
            NewSavedFolder, SaveToSavedTabs, CombineInSplitView, SeparateSplits, KeepPagesLoaded, StopKeepingPagesLoaded,
            Duplicate, Unload, Archive, Delete, SelectAllTabs, SelectAllItems, DeselectAll
        ];
    }

    private SelectionMenuAction(string name, MenuLabel label, string symbol, Func<SelectionMenuSubject, bool> offers,
        Func<SelectionMenuSubject, bool> allows, Action<SelectionMenuSubject, MenuTurn> perform, bool isDestructive = false,
        bool hasShortcut = false) {
        Name = name;
        Label = label;
        Symbol = symbol;
        IsDestructive = isDestructive;
        this.offers = offers;
        this.hasShortcut = hasShortcut;
        this.allows = allows;
        this.perform = perform;
    }

    #endregion

    #region Actions - Lookup

    public static SelectionMenuAction? Named(string? name) => All.FirstOrDefault(action => action.Name == name);

    #endregion

    #region Actions - Menus

    /// The row for `subject`, or null when its menu does not hold it.
    internal MenuRow? Row(SelectionMenuSubject subject) => offers(subject)
        ? new MenuActionRow(Label.Counting(subject.Count), new SymbolMenuIcon(Symbol),
            new SelectionMenuChoice(subject.WorkspaceId, subject.SpaceId, subject.Selection, this), allows(subject), IsDestructive)
        : null;

    /// Runs a shortcut action or an action still offered in the menu.
    /// A row the core would refuse now says why, as the Mac's
    /// `BrowserTabBatchActions.perform` shows it in the selection's message.
    internal void Run(SelectionMenuSubject subject, MenuTurn turn) {
        if (hasShortcut || offers(subject)) perform(subject, turn);
    }

    #endregion

    #region Actions - Catalog
    /// A row that clears the captured selection only after its dismissal commits.
    private static SelectionMenuAction Dismissing(string name, MenuLabel label, string symbol,
        Func<SelectionMenuSubject, SessionIntent> intent, bool isDestructive) =>
        new(name, label, symbol, HoldsTabsAlone, subject => subject.Scope.Allows(intent(subject)), (subject, turn) => {
            var followUp = new ClearSidebarSelection(subject.SpaceId, turn.Context.SelectionRevision);
            turn.TryCommit(intent(subject) with { AfterDismissal = followUp }, announces: true);
        }, isDestructive, hasShortcut: true);


    /// A row that commits the intent `intent` makes and then has the window
    /// select what `reselection` leaves, enabled when the session would take
    /// the intent.
    private static SelectionMenuAction Committing(string name, MenuLabel label, string symbol,
        Func<SelectionMenuSubject, SessionIntent> intent, SidebarReselection reselection,
        Func<SelectionMenuSubject, bool> offers, bool isDestructive = false, bool hasShortcut = false) =>
        new(name, label, symbol, offers, subject => subject.Scope.Allows(intent(subject)),
            (subject, turn) => {
                var before = turn.Mark();
                if (turn.TryCommit(intent(subject), announces: true)) reselection.Apply(turn, subject, before);
            },
            isDestructive, hasShortcut);

    /// A row that files the picks at the top level of `placement`'s section,
    /// keeping them selected.
    private static SelectionMenuAction Filing(string name, MenuLabel label, string symbol, TabPlacement placement,
        Func<SelectionMenuSubject, bool> offers) => Committing(name, label, symbol,
        subject => new FileTabs(subject.WorkspaceId, subject.WindowId, subject.SpaceId, subject.Selection, placement,
            FolderId: null, BeforeTabId: null, BeforeFolderId: null, LeavesSplits: false),
        SidebarReselection.Items, offers);

    /// A row that files the picks into a new folder of `kind` at the top
    /// level of `placement`'s section, keeps them selected, opens the saved
    /// tabs when `opensSavedTabs` so the name never edits out of sight, and
    /// starts renaming the folder.
    private static SelectionMenuAction MakingFolder(string name, MenuLabel label, string symbol, TabPlacement placement,
        FolderKind kind, bool opensSavedTabs, Func<SelectionMenuSubject, bool> offers) {
        SessionIntent Making(SelectionMenuSubject subject) => new FolderTabs(subject.WorkspaceId, subject.WindowId,
            subject.SpaceId, subject.Selection, placement, kind.NewTitle, kind.IsGroup);
        return new(name, label, symbol, offers, subject => subject.Scope.Allows(Making(subject)), (subject, turn) => {
            var before = turn.Mark();
            if (!turn.TryCommit(Making(subject), announces: true)) return;
            SidebarReselection.Items.Apply(turn, subject, before);
            var existing = subject.Scope.Space.Folders.Select(folder => folder.Id).ToHashSet();
            if (turn.App.Device.Attached(subject.WorkspaceId)?.Current.ViewedSpace(subject.SpaceId)?.Folders
                    .FirstOrDefault(folder => !existing.Contains(folder.Id)) is not { } made) {
                return;
            }
            if (opensSavedTabs)
                turn.TryCommit(new ExpandSavedTabs(subject.WorkspaceId, subject.SpaceId, IsExpanded: true), announces: false);
            turn.Request(new BeginFolderRename(subject.SpaceId, made.Id));
        });
    }

    /// A row that asks the platform for the action `action` makes in the
    /// turn the row was chosen in.
    private static SelectionMenuAction Requesting(string name, MenuLabel label, string symbol,
        Func<SelectionMenuSubject, MenuTurn, PlatformAction> action, Func<SelectionMenuSubject, bool> offers) =>
        new(name, label, symbol, offers, _ => true, (subject, turn) => turn.Request(action(subject, turn)));

    /// Whether the picks are tabs alone, whose menu offers what acts on tabs.
    private static bool HoldsTabsAlone(SelectionMenuSubject subject) => !subject.HoldsFolders;

    #endregion
}
