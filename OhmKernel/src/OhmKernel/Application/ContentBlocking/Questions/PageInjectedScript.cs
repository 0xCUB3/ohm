using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The scriptlets an engine runs before the scripts of the document at
/// `DocumentUrl` it is about to show, in a page showing the site at `SiteUrl`:
/// the page's own document, or a frame's. `DocumentScriptlets.None` when Ohm
/// does not block on the page's site, whatever the frame's, or when the core
/// does not host the page on that engine.
public sealed record PageInjectedScript(Guid PageId, string SiteUrl, string DocumentUrl) : EngineQuestion<DocumentScriptlets> {
    #region Actions - Answering

    internal override DocumentScriptlets Answer(OhmApp app, Engine engine) =>
        app.Pages.Hosted(PageId) is { } page && ReferenceEquals(page.Engine, engine)
            && app.Device.Blocks(page.SpaceId, new WebAddress(SiteUrl).Origin)
            ? app.Filters.Scriptlets(DocumentUrl, protectedPage: app.HasNativeLoginTestSession) : DocumentScriptlets.None;

    #endregion
}
