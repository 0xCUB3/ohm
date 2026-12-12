using OhmKernel.Application;

namespace OhmKernel.Contracts;

#region Types

/// What a Space's menu in the manual setup acts on: one Space of the setup,
/// the order of the setup's Spaces that stand on their own, and where the
/// Space stands among them, or -1 for a Sub-Space.
internal sealed record SetupSpaceMenuSubject(SetupDraftSpace Space, IReadOnlyList<Guid> Order, int Index);

#endregion

/// A row of the menu of a Space in the manual setup, as the Mac's
/// `BrowserSetupSpacesPage.arrangeMenu` offers it: moving a Space that stands
/// on its own up or down among the others, and taking out one the setup made.
/// `All` is append-only, since a row travels as its index.
public sealed class SetupSpaceMenuAction {
    #region Static Variables

    public static readonly SetupSpaceMenuAction MoveUp = Moving(name: "moveUp", MenuLabel.MoveUp, symbol: "arrow.up", step: -1);

    public static readonly SetupSpaceMenuAction MoveDown = Moving(name: "moveDown", MenuLabel.MoveDown, symbol: "arrow.down",
        step: 1);

    /// Leaves a Space the setup made out of it; a setup never removes a
    /// Space the browser has.
    public static readonly SetupSpaceMenuAction RemoveSpace = new(name: "removeSpace", MenuLabel.RemoveSpace, symbol: "trash",
        offers: subject => subject.Space.IsNew,
        perform: (subject, turn) => turn.Commit(new RemoveSetupSpace(subject.Space.SpaceId)),
        isDestructive: true);

    public static IReadOnlyList<SetupSpaceMenuAction> All { get; } = [MoveUp, MoveDown, RemoveSpace];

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

    /// Whether the Space's menu holds the row.
    private readonly Func<SetupSpaceMenuSubject, bool> offers;

    /// What choosing the row does, in the turn it was chosen in.
    private readonly Action<SetupSpaceMenuSubject, MenuTurn> perform;

    #endregion

    #region Constructors

    private SetupSpaceMenuAction(string name, MenuLabel label, string symbol, Func<SetupSpaceMenuSubject, bool> offers,
        Action<SetupSpaceMenuSubject, MenuTurn> perform, bool isDestructive = false) {
        Name = name;
        Label = label;
        Symbol = symbol;
        IsDestructive = isDestructive;
        this.offers = offers;
        this.perform = perform;
    }

    #endregion

    #region Actions - Lookup

    public static SetupSpaceMenuAction? Named(string? name) => All.FirstOrDefault(action => action.Name == name);

    /// The Space `spaceId` of the setup in progress over `workspaceId`, among
    /// the setup's Spaces that stand on their own, or null when there is no
    /// such setup or Space.
    internal static SetupSpaceMenuSubject? Subject(OhmApp app, Guid workspaceId, Guid spaceId) {
        if (app.Device.ManualSetup(workspaceId) is not { } draft
            || draft.Spaces.FirstOrDefault(space => space.SpaceId == spaceId) is not { } space) {
            return null;
        }
        List<Guid> order = [.. draft.Spaces.Where(candidate => candidate.PrimaryId is null).Select(candidate => candidate.SpaceId)];
        return new(space, order, order.IndexOf(spaceId));
    }

    #endregion

    #region Actions - Menus

    /// The row for `subject` in the setup of `workspaceId`, or null when its
    /// menu does not hold it.
    internal MenuRow? Row(Guid workspaceId, SetupSpaceMenuSubject subject) => offers(subject)
        ? new MenuActionRow(Label.Plain(), new SymbolMenuIcon(Symbol),
            new SetupSpaceMenuChoice(workspaceId, subject.Space.SpaceId, this), IsDestructive: IsDestructive)
        : null;

    /// Does what choosing the row asks, when `subject`'s menu still holds it.
    internal void Run(SetupSpaceMenuSubject subject, MenuTurn turn) {
        if (offers(subject)) perform(subject, turn);
    }

    #endregion

    #region Actions - Catalog

    /// A row that moves a Space that stands on its own to where the one
    /// `step` places along stands, offered while there is one.
    private static SetupSpaceMenuAction Moving(string name, MenuLabel label, string symbol, int step) => new(name, label, symbol,
        offers: subject => subject.Index >= 0 && subject.Index + step >= 0 && subject.Index + step < subject.Order.Count,
        perform: (subject, turn) => turn.Commit(new MoveSetupSpace(subject.Space.SpaceId, subject.Order[subject.Index + step])));

    #endregion
}
