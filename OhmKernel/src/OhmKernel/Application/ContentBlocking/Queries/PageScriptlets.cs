using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The scriptlets a document at `DocumentUrl` runs before its own scripts, in
/// a page of `SpaceId` showing the site at `SiteUrl`: the page's own document,
/// or a frame's. `DocumentScriptlets.None` when Ohm does not block on the
/// page's site, whatever the frame's.
public sealed record PageScriptlets(Guid SpaceId, string SiteUrl, string DocumentUrl) : Query<DocumentScriptlets> {
    #region Actions - Answering

    /// The filter answers outside the core's lock, which only whether Ohm
    /// blocks on the site is read under.
    internal override bool AnsweredUnderLock => false;

    internal override DocumentScriptlets Answer(OhmApp app) =>
        app.BlocksContent(SpaceId, new WebAddress(SiteUrl).Origin) ? app.Filters.Scriptlets(DocumentUrl) : DocumentScriptlets.None;

    #endregion
}
