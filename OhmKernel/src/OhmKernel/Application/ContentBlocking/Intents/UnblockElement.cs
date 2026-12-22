using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Shows again what the rule Block Element wrote for `Selector` hides on the
/// site `PageUrl` shows: the core removes that rule from the person's own
/// filters. Any other rule stays.
public sealed record UnblockElement(string PageUrl, string Selector) : Intent {
    #region Actions - Content blocking

    internal override IReadOnlyList<Change> Route(OhmApp app) =>
        app.ChangeFilterSubscriptions(() => ElementRule.HostOf(PageUrl) is { } host
            && app.Device.RemoveCustomFilters(line => ElementRule.SelectorOn(line, host) == Selector.Trim()));

    #endregion
}
