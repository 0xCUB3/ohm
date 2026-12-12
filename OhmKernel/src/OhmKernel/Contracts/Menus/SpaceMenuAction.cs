using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// A row of a menu that acts on a whole Space: its header's actions, the
/// sidebar's empty area, its row and page in Settings, and its ohm in a
/// group's row, as the Mac's `BrowserSpaceHeaderActionsMenu`,
/// `BrowserSidebarBackgroundAction`, `BrowserSettingsSpaceMenu`,
/// `BrowserSpaceGroupMenuItems` and `BrowserSpaceDeletionMenuItems` offer
/// them. Each row carries its label and symbol, whether it destroys what it
/// acts on, when the Space offers it, when it can run, its title, and what
/// choosing it does; a row that commits an intent is enabled exactly when the
/// session would take it. `All` is append-only, since a row travels as its
/// index.
public sealed partial class SpaceMenuAction {
    #region Static Variables

    public static IReadOnlyList<SpaceMenuAction> All { get; }

    #endregion

    #region Variables

    /// The row's stable name.
    public string Name { get; }

    /// What the row is called, naming the Space where its label does.
    public MenuLabel Label { get; }

    /// The SF Symbol beside the row.
    public string Symbol { get; }

    /// Whether choosing the row destroys what it acts on.
    public bool IsDestructive { get; }

    /// Whether choosing the row while the core would refuse it says why,
    /// rather than doing nothing.
    private readonly bool announces;

    /// Whether the Space's menu holds the row.
    private readonly Func<MenuSpace, bool> offers;

    /// Whether the row can run now.
    private readonly Func<MenuSpace, bool> allows;

    /// The row's title for the Space.
    private readonly Func<MenuSpace, MenuTitle> title;

    /// What choosing the row does, in the turn it was chosen in.
    private readonly Action<MenuSpace, MenuTurn> perform;

    #endregion

    #region Constructors

    /// Builds `All` once every partial file's rows have initialized, in the
    /// order the rows were added.
    static SpaceMenuAction() {
        All = [
            NewSavedFolder, TidyOpenTabs, ShowPasswords, ClosePrivateTabs, OpenSettings, EditSpace, NewSpace, NewSubSpaceHere,
            Rename, EditOhm, MoveUp, MoveDown, MoveLeft, MoveRight, NewSubSpace, SeparateFromPrimary, TurnLockOn, TurnLockOff,
            Delete, DeleteWithSubSpaces, ResetAppearance, ArtworkCredits, MovePickerLeft, MovePickerRight
        ];
    }

    private SpaceMenuAction(string name, MenuLabel label, string symbol, Func<MenuSpace, bool> offers, Func<MenuSpace, bool> allows,
        Action<MenuSpace, MenuTurn> perform, Func<MenuSpace, MenuTitle>? title = null, bool isDestructive = false,
        bool announces = false) {
        Name = name;
        Label = label;
        Symbol = symbol;
        IsDestructive = isDestructive;
        this.announces = announces;
        this.offers = offers;
        this.allows = allows;
        this.perform = perform;
        this.title = title ?? (_ => label.Plain());
    }

    #endregion

    #region Actions - Lookup

    public static SpaceMenuAction? Named(string? name) => All.FirstOrDefault(action => action.Name == name);

    #endregion

    #region Actions - Menus

    /// The row for `scope`, or null when its menu does not hold it.
    internal MenuRow? Row(MenuSpace scope) => offers(scope)
        ? new MenuActionRow(title(scope), new SymbolMenuIcon(Symbol), Choice(scope), allows(scope), IsDestructive)
        : null;

    /// The row for `scope`, enabled only while `isReady` holds too, for a row
    /// whose readiness only the platform knows.
    internal MenuRow? Row(MenuSpace scope, bool isReady) => offers(scope)
        ? new MenuActionRow(title(scope), new SymbolMenuIcon(Symbol), Choice(scope), isReady && allows(scope), IsDestructive)
        : null;

    /// The row for `scope` as a toggle, checked when `isChecked`, or null when
    /// its menu does not hold it.
    internal MenuRow? ToggleRow(MenuSpace scope, bool isChecked) => offers(scope)
        ? new MenuToggleRow(title(scope), new SymbolMenuIcon(Symbol), Choice(scope), isChecked, allows(scope))
        : null;

    /// Does what choosing the row asks, when `scope`'s menu still holds it
    /// enabled, or, for a row that announces, says why the core refuses it.
    internal void Run(MenuSpace scope, MenuTurn turn) {
        if (offers(scope) && (announces || allows(scope))) perform(scope, turn);
    }

    private SpaceMenuChoice Choice(MenuSpace scope) => new(scope.WorkspaceId, scope.Space.Id, this);

    #endregion

    #region Actions - Catalog

    /// A row that commits the intent `intent` makes, enabled when `enables`
    /// holds and the session would take it, then does what `then` does with
    /// the intent it committed. A refusal is announced when `announces`.
    private static SpaceMenuAction Committing<TIntent>(string name, MenuLabel label, string symbol,
        Func<MenuSpace, IIdSource, TIntent> intent, Func<MenuSpace, bool> offers, Func<MenuSpace, bool>? enables = null,
        Action<MenuSpace, MenuTurn, TIntent>? then = null, bool announces = false, Func<MenuSpace, MenuTitle>? title = null)
        where TIntent : SessionIntent {
        var enabled = enables ?? (_ => true);
        return new(name, label, symbol, offers, scope => enabled(scope) && scope.Allows(intent(scope, MenuSpace.CheckIds)),
            (scope, turn) => {
                var committed = intent(scope, turn.App.Ids);
                if (turn.TryCommit(committed, announces)) then?.Invoke(scope, turn, committed);
            },
            title, announces: announces);
    }

    /// A row that asks the platform for the action `action` makes, enabled
    /// when `enables` holds.
    private static SpaceMenuAction Requesting(string name, MenuLabel label, string symbol, Func<MenuSpace, PlatformAction?> action,
        Func<MenuSpace, bool> offers, Func<MenuSpace, bool>? enables = null, Func<MenuSpace, MenuTitle>? title = null,
        bool isDestructive = false) =>
        Requesting(name, label, symbol, (scope, _) => action(scope), offers, enables, title, isDestructive);

    /// A row that asks the platform for the action `action` makes in the turn
    /// it was chosen in, enabled when `enables` holds, doing nothing when
    /// `action` returns null.
    private static SpaceMenuAction Requesting(string name, MenuLabel label, string symbol,
        Func<MenuSpace, MenuTurn, PlatformAction?> action, Func<MenuSpace, bool> offers, Func<MenuSpace, bool>? enables = null,
        Func<MenuSpace, MenuTitle>? title = null, bool isDestructive = false) =>
        new(name, label, symbol, offers, enables ?? (_ => true), (scope, turn) => {
            if (action(scope, turn) is { } requested) turn.Request(requested);
        }, title, isDestructive);

    /// A row that moves the Space one place by `step` in the workspace's
    /// order, enabled while it can move that way.
    private static SpaceMenuAction Reordering(string name, MenuLabel label, string symbol, int step,
        Func<MenuSpace, bool> offers) =>
        new(name, label, symbol, offers,
            scope => scope.Session.MovedSpaceOrder(scope.Space.Id, step) is { } order
                && scope.Allows(new ReorderSpaces(scope.WorkspaceId, order)),
            (scope, turn) => {
                if (scope.Session.MovedSpaceOrder(scope.Space.Id, step) is { } order)
                    turn.TryCommit(new ReorderSpaces(scope.WorkspaceId, order), announces: false);
            });

    /// Whether the sidebar shows the Space's own actions: it stays and is
    /// unlocked.
    private static bool Shows(MenuSpace scope) => !scope.IsLocked && !scope.IsDeleting;

    #endregion
}
