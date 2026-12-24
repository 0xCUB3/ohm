using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// An engine keeps the cookies the core gave it as `WritingId`, so the page
/// they were for can open on it.
public sealed record SiteCookiesWritten(Guid WritingId) : EngineEvent {
    #region Actions - Routing

    internal override void Route(OhmApp app, Engine engine, ChangeFeed changes) =>
        app.Pages.SignIns.Written(WritingId, engine, app.Pages, app.Issue);

    #endregion
}
