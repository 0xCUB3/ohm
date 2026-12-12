using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The scriptlets a page of `SpaceId` runs in its own world at `Url`, before
/// the page's scripts, as one script: empty when Ohm does not block on the
/// site, or the filter runs none there.
public sealed record PageScriptlets(Guid SpaceId, string Url) : Query<string> {
    #region Actions - Answering

    /// The filter answers outside the core's lock, which only whether Ohm
    /// blocks on the site is read under.
    internal override bool AnsweredUnderLock => false;

    internal override string Answer(OhmApp app) =>
        app.BlocksContent(SpaceId, new WebAddress(Url).Origin) ? app.Filters.Scriptlets(Url) : "";

    #endregion
}
