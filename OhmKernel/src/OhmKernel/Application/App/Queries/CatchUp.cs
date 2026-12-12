using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// What a read model that starts after the app missed: the engines and the
/// shortcuts they offer as the core last published them, the search catalog,
/// the device's page preferences, where each Space's downloads go on this
/// device, the open browsing windows, every page open now, every profile's
/// downloads, and the questions still waiting on the person. A host whose
/// views share one read model, as the
/// Mac's do, never asks. One whose windows each keep their own, as the desktop
/// interface's do, asks once a window's read model has opened its workspace,
/// and applies the answer as a batch: a window that opens late, or whose
/// interface loads again over pages its engine still holds, shows those pages
/// instead of asking for new ones.
/// A Quick Window may name the private workspace it borrows from its opener.
/// That snapshot is included only when the core still holds the workspace.
public sealed record CatchUp(Guid? PrivateWorkspaceId = null) : Query<CaughtUp> {
    #region Actions - Answering

    internal override CaughtUp Answer(OhmApp app) {
        var engines = app.PublishedEngines;
        ShortcutsChanged shortcuts;
        SearchCatalog catalog;
        PagePreferences pagePreferences;
        IReadOnlyList<SpaceDownloadPreferences> downloads;
        Change[] windows;
        lock (app.Device.Gate) {
            shortcuts = app.Device.Shortcuts(Engines.OfferedCommands(engines, app.Device.Platform));
            catalog = app.Device.SearchCatalog;
            pagePreferences = app.Device.Pages;
            downloads = app.Device.Downloads;
            windows = [.. app.Device.PublishedWindows.Values
                .Where(window => window.WorkspaceId == app.Device.PersistentWorkspace)
                .Select(window => (Change)new WindowChanged(window))];
        }
        Change[] pages;
        lock (app.Gate) pages = [
            .. app.Pages.All.Select(page => (Change)new PageOpened(page.State)),
            .. app.Pages.All.Select(page => page.WindowHandoff?.Notice).OfType<OfferedWindowAdopted>(),
        ];
        Change[] privateWorkspace = PrivateWorkspaceId is { } id && app.Device.Attached(id) is { Kind.IsPrivate: true } workspace
            ? [new WorkspaceOpened(id, workspace.Kind, workspace.Current)]
            : [];
        return new([
            .. privateWorkspace,
            new EnginesChanged(engines),
            shortcuts,
            SearchCatalogChanged.Of(catalog),
            new PagePreferencesChanged(pagePreferences),
            new DownloadPreferencesChanged(downloads),
            .. windows,
            .. pages,
            .. app.Downloads.Ledger.Items.Select((download, position) => (Change)new DownloadUpdated(download, position)),
            .. app.AskedQuestions.Waiting,
        ]);
    }

    #endregion
}
