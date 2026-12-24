using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// An engine read the cookies the core asked for as `ReadingId`, so a page
/// moving between engines can take its sign-in along.
public sealed record SiteCookiesRead(Guid ReadingId, IReadOnlyList<SiteCookie> Cookies) : EngineEvent {
    #region Actions - Routing

    internal override void Route(OhmApp app, Engine engine, ChangeFeed changes) =>
        app.Pages.SignIns.Read(ReadingId, engine, Cookies, app.Pages, app.Issue);

    #endregion
}
