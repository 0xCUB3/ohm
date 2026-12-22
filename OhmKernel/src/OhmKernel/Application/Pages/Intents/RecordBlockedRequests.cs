using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// The content filter stopped requests of the document the page shows, by the
/// host each was for, or the page shows a new document, which starts the
/// page's count afresh. The page's count is published by registrable domain,
/// and the privacy report keeps it unless the page is private. A host that
/// does not read is left out.
public sealed record RecordBlockedRequests(Guid PageId, bool StartsDocument, IReadOnlyList<BlockedHost> Hosts) : PageIntent {
    #region Actions - Pages

    internal override void Apply(Pages pages, PageTurn turn) {
        var page = pages.Known(PageId);
        var requests = Hosts.Where(blocked => blocked.Count > 0 && blocked.Host.Length is > 0 and <= SiteOrigin.MaximumHostLength)
            .GroupBy(blocked => SiteDomain.Registrable(blocked.Host))
            .ToDictionary(domain => domain.Key, domain => domain.Sum(blocked => blocked.Count), StringComparer.Ordinal);
        if (page.Block(StartsDocument, requests)) turn.Changes.Publish(new PageBlockingChanged(page.Id, page.Blocking));
        pages.Device.RecordBlocked(page, requests, pages.Clock.Now);
    }

    #endregion
}
