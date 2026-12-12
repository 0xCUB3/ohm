namespace OhmKernel.Contracts;

/// A row of the platform's own standard menus, as the Mac's menu bar takes
/// them from AppKit (`BrowserMacMenuBar`): the Edit menu's text editing, which
/// acts on what has the keyboard, View's full screen, the Window menu's
/// arrangement, and Quit Ohm, which ends the application menu. A platform without a menu bar draws them in its application
/// menu (`AppMenu`), with the keys it runs them with there, Command standing
/// for its Ctrl, and does what one asks itself (`PerformStandardMenuAction`).
/// A row that toggles a state the window is in, as full screen is, is named
/// for leaving it while the window is in it. `All` is append-only, since a
/// row travels as its index.
public sealed class StandardMenuAction {
    #region Static Variables

    public static readonly StandardMenuAction Undo = new(name: "undo", MenuLabel.Undo, symbol: "arrow.uturn.backward",
        keys: Command("z"));
    public static readonly StandardMenuAction Redo = new(name: "redo", MenuLabel.Redo, symbol: "arrow.uturn.forward",
        keys: Command("y"));
    public static readonly StandardMenuAction Cut = new(name: "cut", MenuLabel.Cut, symbol: "scissors", keys: Command("x"));
    public static readonly StandardMenuAction Copy = new(name: "copy", MenuLabel.Copy, symbol: "doc.on.doc", keys: Command("c"));
    public static readonly StandardMenuAction Paste = new(name: "paste", MenuLabel.Paste, symbol: "doc.on.clipboard",
        keys: Command("v"));
    public static readonly StandardMenuAction PasteAndMatchStyle = new(name: "pasteAndMatchStyle", MenuLabel.PasteAndMatchStyle,
        symbol: "clipboard", keys: Command("v", ShortcutModifiers.Shift));
    public static readonly StandardMenuAction Delete = new(name: "delete", MenuLabel.Delete, symbol: "delete.left", keys: null);
    public static readonly StandardMenuAction SelectAll = new(name: "selectAll", MenuLabel.SelectAll, symbol: "text.cursor",
        keys: Command("a"));

    /// Enters full screen, or leaves it while the window is in it.
    public static readonly StandardMenuAction ToggleFullScreen = new(name: "toggleFullScreen", MenuLabel.EnterFullScreen,
        symbol: "arrow.up.left.and.arrow.down.right", keys: null, activeLabel: MenuLabel.ExitFullScreen,
        activeSymbol: "arrow.down.right.and.arrow.up.left");

    public static readonly StandardMenuAction Minimize = new(name: "minimize", MenuLabel.Minimize, symbol: "minus.rectangle",
        keys: null);

    /// Fills the screen with the window, or restores its size while it does,
    /// as the Mac's Zoom does and Windows names it.
    public static readonly StandardMenuAction Zoom = new(name: "zoom", MenuLabel.Maximize, symbol: "macwindow", keys: null,
        activeLabel: MenuLabel.Restore, activeSymbol: "rectangle.compress.vertical");

    public static readonly StandardMenuAction BringAllToFront = new(name: "bringAllToFront", MenuLabel.BringAllToFront,
        symbol: "macwindow.on.rectangle", keys: null);

    /// Quits Ohm, asking first as the person chose and as pages and
    /// downloads in progress ask, as the Mac's Quit Ohm does.
    public static readonly StandardMenuAction Quit = new(name: "quit", MenuLabel.QuitOhm, symbol: "power", keys: null);

    public static IReadOnlyList<StandardMenuAction> All { get; } = [
        Undo, Redo, Cut, Copy, Paste, PasteAndMatchStyle, Delete, SelectAll, ToggleFullScreen, Minimize, Zoom, BringAllToFront,
        Quit
    ];

    #endregion

    #region Variables

    /// The row's stable name.
    public string Name { get; }

    /// What the row is called.
    public MenuLabel Label { get; }

    /// What the row is called while the window is in the state it toggles.
    public MenuLabel? ActiveLabel { get; }

    /// The SF Symbol beside the row.
    public string Symbol { get; }

    /// The SF Symbol beside the row while the window is in the state it
    /// toggles.
    public string? ActiveSymbol { get; }

    /// The keys that run the row, or none.
    public KeyCombination? Keys { get; }

    #endregion

    #region Constructors

    private StandardMenuAction(string name, MenuLabel label, string symbol, KeyCombination? keys, MenuLabel? activeLabel = null,
        string? activeSymbol = null) {
        Name = name;
        Label = label;
        Symbol = symbol;
        Keys = keys;
        ActiveLabel = activeLabel;
        ActiveSymbol = activeSymbol;
    }

    #endregion

    #region Actions - Lookup

    public static StandardMenuAction? Named(string? name) => All.FirstOrDefault(action => action.Name == name);

    #endregion

    #region Actions - Menus

    /// The row, named for the state the window is in when `isActive`.
    internal MenuRow Row(bool isActive = false) => new MenuActionRow(
        (isActive ? ActiveLabel ?? Label : Label).Plain(), new SymbolMenuIcon(isActive ? ActiveSymbol ?? Symbol : Symbol),
        new StandardMenuChoice(this), IsEnabled: true, IsDestructive: false, Keys);

    #endregion

    #region Actions - Catalog

    /// `key` with Command and `modifiers`, which a platform without Command
    /// presses with Ctrl.
    private static KeyCombination Command(string key, ShortcutModifiers modifiers = ShortcutModifiers.None) =>
        new(key, IsSpecialKey: false, ShortcutModifiers.Command | modifiers);

    #endregion
}
