using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The document asked for an unsupported key system. Prepare an automatic
/// move once per document when another engine plays protected media, honoring
/// its before-unload decision first, or publish `ProtectedMediaUnplayable`
/// once per document when no registered engine on this device can play it.
public sealed record ProtectedMediaUnavailable(Guid PageId, KeySystem KeySystem) : PageEvent(PageId) {
    #region Actions - Pages

    /// An explicit site choice wins over automatic fallback and unplayable
    /// notices, and so does an engine the person moved this page to. A page that moved once never bounces back because the other
    /// engine also probes.
    internal override void Apply(Pages pages, Page page, PageTurn turn) {
        if (page.Phase != PagePhase.Live || pages.Shown(page) is not { } space) return;
        var address = page.DocumentAddress;
        var origin = address is null ? null : new WebAddress(address).Origin;
        if (address is not null && page.KeepsEngine(address)) return;
        if (origin is not null && pages.Device.ChosenEngine(space.Id, origin) is not null) return;
        if (pages.Engines.PlayingProtectedMedia(page.Engine) is { } fallback) {
            if (page.MovedFor(RehostReason.ProtectedMedia) || address is null || origin is null || turn.Closing.Underway is not null)
                return;
            if (page.TryProtectedMediaAttempt())
                turn.Closing.Move(page, fallback, address, RehostReason.ProtectedMedia, turn,
                    (spaceId, site) => pages.Device.Choose(spaceId, site, fallback.Kind));
            return;
        }
        if (!page.Engine.Supports(EngineCapability.ProtectedMedia) && page.TryProtectedMediaAttempt())
            turn.Changes.Publish(new ProtectedMediaUnplayable(PageId, KeySystem));
    }

    #endregion
}
