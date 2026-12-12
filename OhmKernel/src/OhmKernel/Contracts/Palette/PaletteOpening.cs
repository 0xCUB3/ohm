using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// An opening, its exact key mask, and the operation it takes.
public sealed class PaletteOpening {
    #region Static Variables

    /// Uses the source's normal opening path.
    public static readonly PaletteOpening Here = new(name: "here", modifiers: ShortcutModifiers.None, title: null,
        symbol: "arrow.turn.down.left", offered: (_, _) => true,
        move: (pick, target) => pick.Origin.Surface.OpensNatively ? pick.Native(target) : new PaletteCommitMove(pick),
        open: (pick, target, context) => pick.OpenHere(target, context));

    /// Opens a tab behind the one on show.
    public static readonly PaletteOpening BackgroundTab = new(name: "backgroundTab", modifiers: ShortcutModifiers.Command,
        title: "Open in Background", symbol: "square.on.square", offered: OffersTabOpening,
        move: (pick, _) => new PaletteCommitMove(pick), open: (pick, target, context) => pick.OpenBackground(target, context));

    /// Shows a newly opened tab.
    public static readonly PaletteOpening NewTab = new(name: "newTab", modifiers: ShortcutModifiers.Command | ShortcutModifiers.Shift,
        title: "Open in New Tab", symbol: "plus.square.on.square", offered: OffersTabOpening,
        move: (pick, _) => new PaletteCommitMove(pick), open: (pick, target, context) => pick.OpenNewTab(target, context));

    /// Opens beside the source tab in Split View.
    public static readonly PaletteOpening SplitView = new(name: "splitView", modifiers: ShortcutModifiers.Shift,
        title: "Open in Split View", symbol: "rectangle.split.2x1", offered: (platform, origin) =>
            platform.Palette.OffersSplitOpening && origin.TabId is not null,
        move: (pick, _) => new PaletteCommitMove(pick), open: (pick, target, context) => pick.OpenSplit(target, context));

    /// Opens in the host's Quick Window.
    public static readonly PaletteOpening QuickWindow = new(name: "quickWindow", modifiers: ShortcutModifiers.Option,
        title: "Open in Quick Window", symbol: "macwindow", offered: (platform, origin) =>
            platform.Palette.OffersQuickWindowOpening && origin.TabId is not null,
        move: (pick, target) => pick.Native(target), open: null);

    /// Every opening in stable wire order.
    public static IReadOnlyList<PaletteOpening> All { get; } = [Here, BackgroundTab, NewTab, SplitView, QuickWindow];

    #endregion

    #region Variables

    /// The opening's stable name.
    public string Name { get; }

    /// The keys that choose it.
    public ShortcutModifiers Modifiers { get; }

    /// The opening hint, when the default symbol alone does not describe it.
    [Localized]
    public string? Title { get; }

    /// The symbol drawn in the opening hint.
    public string Symbol { get; }

    /// The platform and origin facts an alternate needs.
    private readonly Func<DevicePlatform, PaletteOrigin, bool> offered;

    /// Projects this opening into a host move.
    private readonly Func<CommitPalettePick, PaletteAddressTarget, PaletteMove> move;

    /// Commits this opening when the core owns it.
    private readonly Action<CommitPalettePick, PaletteAddressTarget, PaletteCommitContext>? open;

    #endregion

    #region Constructors

    /// Creates one opening with its hint, eligibility and behavior.
    private PaletteOpening(string name, ShortcutModifiers modifiers, string? title, string symbol,
        Func<DevicePlatform, PaletteOrigin, bool> offered, Func<CommitPalettePick, PaletteAddressTarget, PaletteMove> move,
        Action<CommitPalettePick, PaletteAddressTarget, PaletteCommitContext>? open) {
        Name = name;
        Modifiers = modifiers;
        Title = title;
        Symbol = symbol;
        this.offered = offered;
        this.move = move;
        this.open = open;
    }

    #endregion

    #region Actions - Opening

    /// Finds an opening by its stable name.
    public static PaletteOpening? Named(string? name) => All.FirstOrDefault(opening => opening.Name == name);

    /// Whether the origin and its platform offer this alternate.
    internal bool IsAlternate(DevicePlatform platform, PaletteOrigin origin) =>
        Modifiers != ShortcutModifiers.None && origin.Surface.OffersAlternateOpenings && offered(platform, origin);

    private static bool OffersTabOpening(DevicePlatform platform, PaletteOrigin origin) =>
        origin.TabId is not null || platform.Palette.OffersTabOpeningWithoutSource;

    /// Builds the key choice for an address pick.
    internal PaletteKeyChoice Choice(CommitPalettePick pick, PaletteAddressTarget target) =>
        new(Modifiers, this, move(pick with { Opening = this }, target));

    /// Runs the opening's operation inside the current turn.
    internal void Apply(CommitPalettePick pick, PaletteAddressTarget target, PaletteCommitContext context) {
        if (open is null || pick.Origin.Surface.OpensNatively
            || Modifiers != ShortcutModifiers.None && !IsAlternate(context.App.Device.Platform, pick.Origin))
            throw new Rejected(new PaletteOpeningUnavailable(this));
        open(pick, target, context);
    }

    #endregion
}
