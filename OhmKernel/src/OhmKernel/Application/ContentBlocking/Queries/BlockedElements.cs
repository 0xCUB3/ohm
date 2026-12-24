using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The selectors the person's own filters hide on the site `PageUrl` shows, in
/// the order added, which the page can offer to show again one by one.
public sealed record BlockedElements(string PageUrl) : Query<IReadOnlyList<string>> {
    #region Actions - Answering

    internal override IReadOnlyList<string> Answer(OhmApp app) => ElementRule.HostOf(PageUrl) is { } host
        ? [.. app.Device.FilterChoices.CustomFilters.Split('\n').Select(line => ElementRule.SelectorOn(line, host)).OfType<string>().Distinct()]
        : [];

    #endregion
}
