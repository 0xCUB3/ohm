using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A row of an extension's toolbar menu, as the Mac's
/// `ChromiumExtensionStore.presentMenu` offers it, with the pages its
/// `ExtensionCommand` opens: the extension's own settings, pinning and turning
/// it on or off, the engine's pages that manage extensions, its store
/// listing, and removing it. The core decides whether the Space's extensions
/// may change, so a private window offers only the rows that open pages.
/// `All` is append-only, since a row travels as its index.
public sealed class ExtensionMenuAction {
    #region Static Variables

    /// Opens the extension's side panel, where the window can show one.
    public static readonly ExtensionMenuAction OpenSidePanel = Requesting(name: "openSidePanel", MenuLabel.OpenSidePanel,
        symbol: "sidebar.right", subject => new OpenExtensionSidePanel(subject.SpaceId, subject.ExtensionId),
        offers: subject => subject.Scope.Platform.SupportsExtensionSidePanels);

    /// Opens the extension's own settings page, while it is on.
    public static readonly ExtensionMenuAction ExtensionSettings = Opening(name: "extensionSettings", MenuLabel.ExtensionSettings,
        symbol: "gearshape", subject => subject.Record!.OptionsUrl!,
        offers: subject => subject.MayChange && subject.Record is { OptionsUrl: not null, Enabled: true });

    public static readonly ExtensionMenuAction PinToToolbar = Changing(name: "pinToToolbar", MenuLabel.PinToToolbar,
        symbol: "pin", ExtensionChange.Pin, offers: subject => subject.Changes);

    public static readonly ExtensionMenuAction UnpinFromToolbar = Changing(name: "unpinFromToolbar", MenuLabel.UnpinFromToolbar,
        symbol: "pin.slash", ExtensionChange.Unpin, offers: subject => subject.Changes);

    public static readonly ExtensionMenuAction DisableExtension = Changing(name: "disableExtension", MenuLabel.DisableExtension,
        symbol: "nosign", ExtensionChange.Disable, offers: subject => subject.Changes && subject.Record is { Enabled: true });

    public static readonly ExtensionMenuAction EnableExtension = Changing(name: "enableExtension", MenuLabel.EnableExtension,
        symbol: "checkmark.circle", ExtensionChange.Enable,
        offers: subject => subject.Changes && subject.Record is { Enabled: false });

    /// Opens the extension's page in the engine's extension manager.
    public static readonly ExtensionMenuAction ManageExtension = Opening(name: "manageExtension", MenuLabel.ManageExtension,
        symbol: "slider.horizontal.3", subject => $"chrome://extensions/?id={subject.ExtensionId}", offers: _ => true);

    /// Opens the engine's extension manager.
    public static readonly ExtensionMenuAction ManageExtensions = Opening(name: "manageExtensions", MenuLabel.ManageExtensions,
        symbol: "puzzlepiece.extension", _ => "chrome://extensions/", offers: _ => true);

    /// Opens the extension's listing in the Chrome Web Store, for one that
    /// came from there.
    public static readonly ExtensionMenuAction ViewOnChromeWebStore = Opening(name: "viewOnChromeWebStore",
        MenuLabel.ViewOnChromeWebStore, symbol: "bag",
        subject => $"https://chromewebstore.google.com/detail/{subject.ExtensionId}",
        offers: subject => subject.Record is { FromWebStore: true });

    /// Asks the person to confirm removing the extension from the Space's
    /// profile.
    public static readonly ExtensionMenuAction RemoveExtension = Requesting(name: "removeExtension", MenuLabel.RemoveExtension,
        symbol: "trash", subject => new ConfirmRemoveExtension(subject.SpaceId, subject.ExtensionId),
        offers: subject => subject.Changes && subject.Record is not null);

    public static IReadOnlyList<ExtensionMenuAction> All { get; } = [
        OpenSidePanel, ExtensionSettings, PinToToolbar, UnpinFromToolbar, DisableExtension, EnableExtension, ManageExtension,
        ManageExtensions, ViewOnChromeWebStore, RemoveExtension
    ];

    #endregion

    #region Variables

    /// The row's stable name.
    public string Name { get; }

    /// What the row is called.
    public MenuLabel Label { get; }

    /// The SF Symbol beside the row.
    public string Symbol { get; }

    /// Whether the extension's menu holds the row.
    private readonly Func<ExtensionMenuSubject, bool> offers;

    /// Whether the row can run now.
    private readonly Func<ExtensionMenuSubject, bool> allows;

    /// What choosing the row does, in the turn it was chosen in.
    private readonly Action<ExtensionMenuSubject, MenuTurn> perform;

    #endregion

    #region Constructors

    private ExtensionMenuAction(string name, MenuLabel label, string symbol, Func<ExtensionMenuSubject, bool> offers,
        Func<ExtensionMenuSubject, bool> allows, Action<ExtensionMenuSubject, MenuTurn> perform) {
        Name = name;
        Label = label;
        Symbol = symbol;
        this.offers = offers;
        this.allows = allows;
        this.perform = perform;
    }

    #endregion

    #region Actions - Lookup

    public static ExtensionMenuAction? Named(string? name) => All.FirstOrDefault(action => action.Name == name);

    #endregion

    #region Actions - Menus

    /// The row for `subject`, or null when its menu does not hold it.
    internal MenuRow? Row(ExtensionMenuSubject subject) => offers(subject)
        ? new MenuActionRow(Label.Plain(), new SymbolMenuIcon(Symbol),
            new ExtensionMenuChoice(subject.SpaceId, subject.Engine, subject.ExtensionId, this), allows(subject))
        : null;

    /// Does what choosing the row asks, when `subject`'s menu still holds it
    /// enabled.
    internal void Run(ExtensionMenuSubject subject, MenuTurn turn) {
        if (offers(subject) && allows(subject)) perform(subject, turn);
    }

    #endregion

    #region Actions - Catalog

    /// A row that asks the platform for the action `action` makes.
    private static ExtensionMenuAction Requesting(string name, MenuLabel label, string symbol,
        Func<ExtensionMenuSubject, PlatformAction> action, Func<ExtensionMenuSubject, bool> offers) =>
        new(name, label, symbol, offers, _ => true, (subject, turn) => turn.Request(action(subject)));

    /// A row that makes `change` to the extension and has the toolbar follow
    /// it. A row is offered only while the Space's extensions may change, and
    /// the engine refuses the rest, which the core announces.
    private static ExtensionMenuAction Changing(string name, MenuLabel label, string symbol, ExtensionChange change,
        Func<ExtensionMenuSubject, bool> offers) => new(name, label, symbol, offers, _ => true, (subject, turn) => {
            turn.Commit(new ChangeExtension(subject.SpaceId, subject.Engine, subject.ExtensionId, change));
            turn.Request(new RefreshExtensionActions());
        });

    /// A row that opens the page at the address `address` gives in a new tab
    /// of the Space, which the window shows. The intent is made only once the
    /// row is offered, so what the address reads is there then.
    private static ExtensionMenuAction Opening(string name, MenuLabel label, string symbol,
        Func<ExtensionMenuSubject, string> address, Func<ExtensionMenuSubject, bool> offers) {
        OpenTab Open(ExtensionMenuSubject subject, Guid tabId) => new(subject.Scope.WorkspaceId, subject.WindowId, subject.SpaceId,
            tabId, new TabContent(address(subject), View: null, Title: null), TabPlacement.Current, AfterTabId: null, Shows: true,
            PlacesAsNewTab: true, SavesInSavedFolder: false);
        return new(name, label, symbol, offers, subject => subject.Scope.Allows(Open(subject, MenuSpace.CheckIds.Next())),
            (subject, turn) => turn.TryCommit(Open(subject, turn.App.Ids.Next()), announces: false));
    }

    #endregion
}
