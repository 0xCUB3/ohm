using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// What a download's row offers the person. Each phase names its action, and
/// each action carries its label and symbol, when a row offers it, and the
/// intent that carries it out, which choosing it (`DownloadMenuChoice`) runs,
/// from the row's menu or its own button. Opening
/// a finished file offers the platform's destinations instead, labeled by the
/// platform; the action's own label and symbol name the menu that holds them.
public sealed class DownloadRowAction {
    #region Types

    /// The Mac performs an action with its own code, so the one place that
    /// performs it, `DownloadRowAction.request(for:)`, switches over the kind.
    public enum Kinds { Retry, Cancel, Open, Remove, Pause, Resume }

    #endregion

    #region Static Variables

    public static readonly DownloadRowAction Retry = new(Kinds.Retry, name: "retry", title: "Allow Download",
        symbol: "arrow.clockwise",
        isOffered: download => download.Phase.CanRetry,
        intent: download => new RestartDownload(download.Id));

    public static readonly DownloadRowAction Cancel = new(Kinds.Cancel, name: "cancel", title: "Cancel Download",
        symbol: "xmark",
        isOffered: download => download.Phase.IsLive,
        intent: download => new CancelDownload(download.Id, EngineDownloads.CanceledMessage));

    /// Offers a finished file's destinations, which the platform opens itself.
    public static readonly DownloadRowAction Open = new(Kinds.Open, name: "open", title: "Download Actions",
        symbol: "square.and.arrow.up",
        isOffered: download => download.Phase.IsComplete,
        intent: null);

    public static readonly DownloadRowAction Remove = new(Kinds.Remove, name: "remove", title: "Remove Download",
        symbol: "trash", isDestructive: true,
        isOffered: download => !download.Phase.IsLive,
        intent: download => new RemoveDownload(download.Id));

    public static readonly DownloadRowAction Pause = new(Kinds.Pause, name: "pause", title: "Pause Download",
        symbol: "pause",
        isOffered: download => download.CanPause,
        intent: download => new PauseDownload(download.Id));

    public static readonly DownloadRowAction Resume = new(Kinds.Resume, name: "resume", title: "Resume Download",
        symbol: "play",
        isOffered: download => download.CanResume,
        intent: download => new ResumeDownload(download.Id));

    public static IReadOnlyList<DownloadRowAction> All { get; } = [Retry, Cancel, Open, Remove, Pause, Resume];

    /// What a row offers beside its phase's own action, where its engine
    /// allows: the first of these that applies, as the Mac's
    /// `BrowserDownloadRowAction` offers pause or recovery.
    internal static IReadOnlyList<DownloadRowAction> Beside { get; } = [Pause, Resume];

    #endregion

    #region Variables

    private readonly Func<DownloadState, bool> isOffered;
    private readonly Func<DownloadState, DownloadIntent>? intent;

    public Kinds Kind { get; }
    public string Name { get; }

    [Localized]
    public string Title { get; }

    /// The SF Symbol for the action's button.
    public string Symbol { get; }

    /// The action discards something, so its button says so.
    public bool IsDestructive { get; }

    /// Whether choosing the action offers the finished file's destinations on
    /// the platform, rather than asking the core to carry it out.
    public bool OpensDestinations => intent is null;

    #endregion

    #region Constructors

    private DownloadRowAction(Kinds kind, string name, string title, string symbol, Func<DownloadState, bool> isOffered,
        Func<DownloadState, DownloadIntent>? intent, bool isDestructive = false) {
        Kind = kind;
        Name = name;
        Title = title;
        Symbol = symbol;
        IsDestructive = isDestructive;
        this.isOffered = isOffered;
        this.intent = intent;
    }

    #endregion

    #region Actions - Lookup

    public static DownloadRowAction? Named(string? name) => All.FirstOrDefault(action => action.Name == name);

    #endregion

    #region Actions - Performing

    /// Whether a row offers this action for `download` as it stands now.
    internal bool IsOfferedFor(DownloadState download) => isOffered(download);

    /// The intent that carries this action out on `download`, or null when a
    /// row no longer offers it or the platform carries it out itself.
    internal DownloadIntent? IntentFor(DownloadState download) => IsOfferedFor(download) ? intent?.Invoke(download) : null;

    /// Carries this action out on `download` in a turn already under way, as
    /// its row's button and its menu ask: nothing when the row no longer
    /// offers it or the platform carries it out itself.
    internal void Run(DownloadState download, MenuTurn turn) =>
        IntentFor(download)?.Run(turn.App, turn.Changes, turn.WindowId);

    #endregion

    #region Actions - Menus

    /// The actions `download`'s menu offers, in the order the Mac's
    /// `BrowserDownloadRowAction` lays its buttons out: pause or recovery,
    /// then the phase's own action, then removing a record that may go. A
    /// finished file's destinations stand in for opening it.
    internal static IReadOnlyList<DownloadRowAction> MenuActions(DownloadState download) => [
        .. new[] { Beside.FirstOrDefault(action => action.IsOfferedFor(download)), download.Phase.PrimaryAction, Remove }
            .OfType<DownloadRowAction>()
            .Distinct()
            .Where(action => action.IsOfferedFor(download) && !action.OpensDestinations)
    ];

    /// The row that carries this action out on `subject`'s download.
    internal MenuRow Row(DownloadMenuSubject subject) => new MenuActionRow(new MenuDownloadActionTitle(this),
        new SymbolMenuIcon(Symbol), new DownloadMenuChoice(subject.WorkspaceId, subject.SpaceId, subject.Download.Id, this),
        IsDestructive: IsDestructive);

    #endregion
}
