using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Shows again what the person blocked on the site `PageUrl` shows: the core
/// removes the rules of their own filters that hide elements on its host.
public sealed record UnblockElements(string PageUrl) : Intent {
    #region Actions - Content blocking

    internal override IReadOnlyList<Change> Route(OhmApp app) => app.ChangeFilters(() => RemoveFilters(app));

    /// Removes the person's element-hiding filters for `PageUrl`'s host and
    /// schedules a filter-list rebuild when any line went.
    internal bool RemoveFilters(OhmApp app) {
        if (ElementRule.HostOf(PageUrl) is not { } host) return false;
        return app.Filters.ApplySubscriptionChange(() => app.Device.RemoveCustomFilters(line => ElementRule.Hides(line, host)));
    }

    #endregion
}
