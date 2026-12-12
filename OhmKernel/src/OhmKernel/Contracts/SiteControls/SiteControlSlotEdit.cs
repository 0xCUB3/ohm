using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The same edits offered by a Mac Site Controls action tile's context menu.
public sealed class SiteControlSlotEdit {
    #region Static Variables

    public static readonly SiteControlSlotEdit Replace = new(name: "replace", label: SiteControlLabel.ReplaceWith,
        symbol: "arrow.left.arrow.right", apply: (turn, choice) => {
            if (choice.Replacement is { } action)
                new PlaceSiteControlTopAction(action, choice.Slot).Apply(turn.App.Device, turn.App.DeviceTurn(turn.Changes));
        });

    public static readonly SiteControlSlotEdit MoveLeft = new(name: "moveLeft", label: SiteControlLabel.MoveLeft,
        symbol: "arrow.left", offset: -1, apply: Move);
    public static readonly SiteControlSlotEdit MoveRight = new(name: "moveRight", label: SiteControlLabel.MoveRight,
        symbol: "arrow.right", offset: 1, apply: Move);

    public static readonly SiteControlSlotEdit Remove = new(name: "remove", label: SiteControlLabel.RemoveFromActions,
        symbol: "minus.circle", apply: (turn, choice) =>
            new RemoveSiteControlTopAction(choice.Expected).Apply(turn.App.Device, turn.App.DeviceTurn(turn.Changes)));

    public static readonly SiteControlSlotEdit Edit = new(name: "edit", label: SiteControlLabel.EditActions,
        symbol: "pencil", opensEditor: true, apply: (_, _) => { });

    public static readonly SiteControlSlotEdit Reset = new(name: "reset", label: SiteControlLabel.ResetActions,
        symbol: "arrow.uturn.backward", apply: (turn, _) =>
            new ResetSiteControlTopActions().Apply(turn.App.Device, turn.App.DeviceTurn(turn.Changes)));

    public static IReadOnlyList<SiteControlSlotEdit> All { get; } = [Replace, MoveLeft, MoveRight, Remove, Edit, Reset];

    #endregion

    #region Variables

    public string Name { get; }
    public SiteControlLabel Label { get; }
    public string Symbol { get; }
    public bool OpensEditor { get; }

    private readonly int offset;
    private readonly Action<MenuTurn, SiteControlSlotChoice> apply;

    #endregion

    #region Constructors

    private SiteControlSlotEdit(string name, SiteControlLabel label, string symbol,
        Action<MenuTurn, SiteControlSlotChoice> apply, int offset = 0, bool opensEditor = false) {
        Name = name;
        Label = label;
        Symbol = symbol;
        OpensEditor = opensEditor;
        this.offset = offset;
        this.apply = apply;
    }

    #endregion

    #region Actions - Choosing

    public static SiteControlSlotEdit? Named(string? name) => All.FirstOrDefault(edit => edit.Name == name);

    internal void Apply(MenuTurn turn, SiteControlSlotChoice choice) => apply(turn, choice);

    private static void Move(MenuTurn turn, SiteControlSlotChoice choice) {
        int index = choice.Slot + choice.Edit.offset;
        if (index < 0 || index >= turn.App.Device.SiteControlTopActions.Actions.Count) return;
        new MoveSiteControlTopAction(choice.Expected, index).Apply(turn.App.Device, turn.App.DeviceTurn(turn.Changes));
    }

    #endregion
}

/// An edit from a tile that still occupies the slot whose menu was opened.
public sealed record SiteControlSlotChoice(SiteControlTarget Target, int Slot, SiteControlAction Expected,
    SiteControlSlotEdit Edit, SiteControlAction? Replacement = null) : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) {
        if (turn.WindowId == Target.WindowId && Target.Current(turn.App) is { SiteControlShowsError: false }
            && turn.App.Device.SiteControlTopActions.Actions.ElementAtOrDefault(Slot) == Expected)
            Edit.Apply(turn, this);
    }

    #endregion
}
