using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Turns a filter list on or off on this device. A list turned on is
/// downloaded at once.
public sealed record SetFilterList(FilterList List, bool IsOn) : Intent {
    #region Actions - Content blocking

    internal override IReadOnlyList<Change> Route(OhmApp app) =>
        app.ChangeFilterSubscriptions(() => app.Device.ChooseFilterLists([(List, IsOn)], app.Filters.StartsOn));

    #endregion
}
