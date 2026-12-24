using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The rows that say which engine the page `PageId` and its site use, wherever
/// a platform offers them: on Reload, a tab, the Page menu, the palette and
/// the engine's name beside the address. None for a page the core does not
/// host, one in a locked Space, or on a device with one engine.
public sealed record PageEngineMenu(Guid PageId) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) =>
        new([.. app.Pages.Hosted(PageId) is { } page ? Rows(app, page) : []]);

    /// The rows for `page`: reloading it once in another engine, then the
    /// engine its site always opens on.
    internal static IEnumerable<MenuRow> Rows(OhmApp app, Page page) =>
        app.Engines.All.Count > 1 && app.Pages.Shown(page) is not null
            ? [.. ReloadInEngineChoice.Rows(app, page), .. AlwaysUseEngineChoice.Rows(app, page)] : [];

    #endregion
}
