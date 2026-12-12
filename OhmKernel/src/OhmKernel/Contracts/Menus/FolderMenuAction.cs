using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// A row of a folder's or group's menu, as the Mac's
/// `BrowserFolderOrganizationMenuContent` offers it, worded and offered as
/// the folder's kind says (`BrowserFolderKind`): a group holds no folders and
/// sits in none, so it offers neither. Each row carries its label and symbol,
/// whether it destroys what it acts on, when the folder offers it, when it can
/// run, and what choosing it does; a row that commits an intent is enabled
/// exactly when the session would take it. `All` is append-only, since a row
/// travels as its index.
public sealed partial class FolderMenuAction {
    #region Static Variables

    public static IReadOnlyList<FolderMenuAction> All { get; }

    #endregion

    #region Variables

    /// The row's stable name.
    public string Name { get; }

    /// What the row is called.
    public MenuLabel Label { get; }

    /// The SF Symbol beside the row.
    public string Symbol { get; }

    /// Whether choosing the row destroys what it acts on.
    public bool IsDestructive { get; }

    /// Whether choosing the row while the core would refuse it says why,
    /// rather than doing nothing.
    private readonly bool announces;

    /// Whether the folder's menu holds the row.
    private readonly Func<FolderMenuSubject, bool> offers;

    /// Whether the row can run now.
    private readonly Func<FolderMenuSubject, bool> allows;

    /// What choosing the row does, in the turn it was chosen in.
    private readonly Action<FolderMenuSubject, MenuTurn> perform;

    #endregion

    #region Constructors

    /// Builds `All` once every partial file's rows have initialized, in the
    /// order the rows were added.
    static FolderMenuAction() {
        All = [
            NewNestedFolder, RenameFolder, RenameGroup, FolderIcon, FolderColor, GroupColor, ConvertToGroup, ConvertToFolder,
            MoveToSavedTabs, MoveGroupToSavedTabs, MoveToCurrentTabs, MoveToTopLevel, ArchiveTabs, DeleteFolder, Ungroup,
            AddToSelection, SelectAllItems, UnloadAllTabs
        ];
    }

    private FolderMenuAction(string name, MenuLabel label, string symbol, Func<FolderMenuSubject, bool> offers,
        Func<FolderMenuSubject, bool> allows, Action<FolderMenuSubject, MenuTurn> perform, bool isDestructive = false,
        bool announces = false) {
        Name = name;
        Label = label;
        Symbol = symbol;
        IsDestructive = isDestructive;
        this.announces = announces;
        this.offers = offers;
        this.allows = allows;
        this.perform = perform;
    }

    #endregion

    #region Actions - Lookup

    public static FolderMenuAction? Named(string? name) => All.FirstOrDefault(action => action.Name == name);

    #endregion

    #region Actions - Menus

    /// The row for `subject`, or null when its menu does not hold it.
    internal MenuRow? Row(FolderMenuSubject subject) => offers(subject)
        ? new MenuActionRow(Label.Plain(), new SymbolMenuIcon(Symbol),
            new FolderMenuChoice(subject.WorkspaceId, subject.SpaceId, subject.Folder.Id, this), allows(subject), IsDestructive)
        : null;

    /// Does what choosing the row asks, when `subject`'s menu still holds it
    /// enabled, or, for a row that announces, says why the core refuses it.
    internal void Run(FolderMenuSubject subject, MenuTurn turn) {
        if (offers(subject) && (announces || allows(subject))) perform(subject, turn);
    }

    #endregion

    #region Actions - Catalog

    /// A row that commits the intent `intent` makes, enabled when `enables`
    /// holds and the session would take it. A refusal is announced only when
    /// `announces`, as the Mac's batch actions show one.
    private static FolderMenuAction Committing(string name, MenuLabel label, string symbol,
        Func<FolderMenuSubject, IIdSource, SessionIntent> intent, Func<FolderMenuSubject, bool> offers,
        Func<FolderMenuSubject, bool>? enables = null, bool announces = false, bool isDestructive = false) {
        var enabled = enables ?? (_ => true);
        return new(name, label, symbol, offers,
            subject => enabled(subject) && subject.Scope.Allows(intent(subject, MenuSpace.CheckIds)),
            (subject, turn) => turn.TryCommit(intent(subject, turn.App.Ids), announces), isDestructive, announces);
    }

    /// A row that asks the platform for the action `action` makes, enabled
    /// when `enables` holds.
    private static FolderMenuAction Requesting(string name, MenuLabel label, string symbol,
        Func<FolderMenuSubject, PlatformAction> action, Func<FolderMenuSubject, bool> offers,
        Func<FolderMenuSubject, bool>? enables = null, bool isDestructive = false) =>
        new(name, label, symbol, offers, enables ?? (_ => true), (subject, turn) => turn.Request(action(subject)), isDestructive);

    /// A row that moves the folder, with what it holds, to the top level of
    /// `placement`'s section.
    private static FolderMenuAction Moving(string name, MenuLabel label, string symbol, TabPlacement placement,
        Func<FolderMenuSubject, bool> offers) => Committing(name, label, symbol,
        (subject, _) => new MoveFolder(subject.WorkspaceId, subject.SpaceId, subject.Folder.Id, placement, ParentId: null,
            BeforeFolderId: null, BeforeTabId: null),
        offers);

    /// Whether the folder is of `kind`.
    private static Func<FolderMenuSubject, bool> Of(FolderKind kind) => subject => subject.Kind == kind;

    #endregion
}
