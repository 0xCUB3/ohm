using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A row of the menu of a split as a whole, as the Mac's
/// `BrowserSidebarSplitGroupContextMenu` offers it: naming and coloring the
/// split, and the two ways it ends. What belongs to one card is on that
/// card's own tab menu. `All` is append-only, since a row travels as its
/// index.
public sealed class SplitGroupMenuAction {
    #region Static Variables

    public static readonly SplitGroupMenuAction Rename = Requesting(name: "rename", MenuLabel.RenameSplitView, symbol: "pencil",
        subject => new BeginSplitGroupRename(subject.SpaceId, subject.GroupId));

    public static readonly SplitGroupMenuAction ChangeIcon = Requesting(name: "changeIcon", MenuLabel.ChangeIcon,
        symbol: "face.smiling", subject => new PickSplitGroupIcon(subject.SpaceId, subject.GroupId));

    public static readonly SplitGroupMenuAction ChangeColor = Requesting(name: "changeColor", MenuLabel.ChangeColor,
        symbol: "paintpalette", subject => new PickSplitGroupColor(subject.SpaceId, subject.GroupId));

    /// Ends the split, keeping its tabs.
    public static readonly SplitGroupMenuAction SeparateAllTabs = Committing(name: "separateAllTabs", MenuLabel.SeparateAllTabs,
        symbol: "rectangle.split.2x1.slash", subject => new DissolveSplit(subject.WorkspaceId, subject.SpaceId, subject.GroupId),
        offers: _ => true, isDestructive: false);

    /// Archives the tabs of a split of the open tabs. The Mac closes each
    /// card through its page first (`closeSplit` in
    /// `OhmShared/Features/Sidebar/Components/BrowserSidebarSplitGroupRow/BrowserSidebarSplitGroupRow.swift`,
    /// whose closes ask each page whether it may go); that gating is added
    /// when the Mac adopts this row. Until then it commits at once, as the
    /// desktop interface does today.
    public static readonly SplitGroupMenuAction CloseSplit = Committing(name: "closeSplit", MenuLabel.CloseSplit, symbol: "xmark",
        subject => new CloseTabs(subject.WorkspaceId, subject.WindowId, subject.SpaceId, subject.Selection),
        offers: subject => subject.IsOpen, isDestructive: true);

    public static IReadOnlyList<SplitGroupMenuAction> All { get; } = [Rename, ChangeIcon, ChangeColor, SeparateAllTabs, CloseSplit];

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

    /// Whether the split's menu holds the row.
    private readonly Func<SplitGroupMenuSubject, bool> offers;

    /// Whether the row can run now.
    private readonly Func<SplitGroupMenuSubject, bool> allows;

    /// What choosing the row does, in the turn it was chosen in.
    private readonly Action<SplitGroupMenuSubject, MenuTurn> perform;

    #endregion

    #region Constructors

    private SplitGroupMenuAction(string name, MenuLabel label, string symbol, Func<SplitGroupMenuSubject, bool> offers,
        Func<SplitGroupMenuSubject, bool> allows, Action<SplitGroupMenuSubject, MenuTurn> perform, bool isDestructive) {
        Name = name;
        Label = label;
        Symbol = symbol;
        IsDestructive = isDestructive;
        this.offers = offers;
        this.allows = allows;
        this.perform = perform;
    }

    #endregion

    #region Actions - Lookup

    public static SplitGroupMenuAction? Named(string? name) => All.FirstOrDefault(action => action.Name == name);

    #endregion

    #region Actions - Menus

    /// The row for `subject`, or null when its menu does not hold it.
    internal MenuRow? Row(SplitGroupMenuSubject subject) => offers(subject)
        ? new MenuActionRow(Label.Plain(), new SymbolMenuIcon(Symbol),
            new SplitGroupMenuChoice(subject.WorkspaceId, subject.SpaceId, subject.GroupId, this), allows(subject), IsDestructive)
        : null;

    /// Does what choosing the row asks, when `subject`'s menu still holds it
    /// enabled.
    internal void Run(SplitGroupMenuSubject subject, MenuTurn turn) {
        if (offers(subject) && allows(subject)) perform(subject, turn);
    }

    #endregion

    #region Actions - Catalog

    /// A row that asks the platform for the action `action` makes.
    private static SplitGroupMenuAction Requesting(string name, MenuLabel label, string symbol,
        Func<SplitGroupMenuSubject, PlatformAction> action) =>
        new(name, label, symbol, _ => true, _ => true, (subject, turn) => turn.Request(action(subject)), isDestructive: false);

    /// A row that commits the intent `intent` makes, enabled while the
    /// session would take it.
    private static SplitGroupMenuAction Committing(string name, MenuLabel label, string symbol,
        Func<SplitGroupMenuSubject, SessionIntent> intent, Func<SplitGroupMenuSubject, bool> offers, bool isDestructive) =>
        new(name, label, symbol, offers, subject => subject.Scope.Allows(intent(subject)),
            (subject, turn) => turn.TryCommit(intent(subject), announces: false), isDestructive);

    #endregion
}
