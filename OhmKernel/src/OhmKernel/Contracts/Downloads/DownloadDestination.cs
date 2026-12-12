using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Where a finished download can go from its row. Each platform offers its own
/// subset on `DevicePlatform.DownloadDestinations`. Chosen from a download's
/// menu or its row's own button (`DownloadDestinationChoice`), a destination
/// asks the platform for the action that takes the file there. "Show in
/// Finder" and "Show in Explorer" are each the platform's own. `All` is
/// append-only, since a destination travels as its index.
public sealed class DownloadDestination {
    #region Static Variables

    public static readonly DownloadDestination Open = new(name: "open", title: "Open",
        symbol: "arrow.up.forward.square", request: downloadId => new OpenDownloadFile(downloadId));
    public static readonly DownloadDestination RevealInFinder = new(name: "revealInFinder",
        title: "Show in Finder", symbol: "magnifyingglass", request: downloadId => new RevealDownloadInFolder(downloadId));
    public static readonly DownloadDestination QuickLook = new(name: "quickLook", title: "Quick Look",
        symbol: "eye", request: downloadId => new ShowDownloadPreview(downloadId));
    public static readonly DownloadDestination Share = new(name: "share", title: "Share…",
        symbol: "square.and.arrow.up", request: downloadId => new BeginDownloadShare(downloadId));
    public static readonly DownloadDestination Files = new(name: "files", title: "Save to Files…",
        symbol: "folder.badge.plus", request: downloadId => new BeginDownloadSaveToFiles(downloadId));
    public static readonly DownloadDestination RevealInExplorer = new(name: "revealInExplorer",
        title: "Show in Explorer", symbol: "magnifyingglass", request: downloadId => new RevealDownloadInFolder(downloadId));

    public static IReadOnlyList<DownloadDestination> All { get; } =
        [Open, RevealInFinder, QuickLook, Share, Files, RevealInExplorer];

    #endregion

    #region Variables

    public string Name { get; }

    [Localized]
    public string Title { get; }

    /// The SF Symbol beside the destination's title.
    public string Symbol { get; }

    /// The platform action that takes the download's file here.
    private readonly Func<Guid, PlatformAction> request;

    #endregion

    #region Constructors

    private DownloadDestination(string name, string title, string symbol, Func<Guid, PlatformAction> request) {
        Name = name;
        Title = title;
        Symbol = symbol;
        this.request = request;
    }

    #endregion

    #region Actions - Lookup

    public static DownloadDestination? Named(string? name) => All.FirstOrDefault(destination => destination.Name == name);

    /// Whether `download`'s file can go anywhere: it finished and was saved.
    internal static bool Reaches(DownloadState download) => download.Phase.IsComplete && download.Destination is not null;

    /// Whether `download`'s file can go here on `platform` now.
    internal bool IsOfferedFor(DownloadState download, DevicePlatform platform) =>
        Reaches(download) && platform.DownloadDestinations.Contains(this);

    /// The places `download`'s file can go on `platform`, in the platform's
    /// order, or none until it finished and was saved.
    internal static IReadOnlyList<DownloadDestination> Offered(DownloadState download, DevicePlatform platform) =>
        [.. platform.DownloadDestinations.Where(destination => destination.IsOfferedFor(download, platform))];

    #endregion

    #region Actions - Menus

    /// The row that takes `subject`'s file here.
    internal MenuRow Row(DownloadMenuSubject subject) => new MenuActionRow(new MenuDownloadDestinationTitle(this),
        new SymbolMenuIcon(Symbol), new DownloadDestinationChoice(subject.WorkspaceId, subject.SpaceId, subject.Download.Id, this));

    /// Asks the platform to take `subject`'s file here, while it can go here.
    internal void Run(DownloadMenuSubject subject, MenuTurn turn) {
        if (IsOfferedFor(subject.Download, subject.Scope.Platform)) turn.Request(request(subject.Download.Id));
    }

    #endregion
}
