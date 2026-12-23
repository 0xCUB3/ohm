using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Adds the filter list at `Url`, on; it is downloaded at once. A list the
/// catalog has is turned on there instead. Refused for an address that is not
/// https, or past the most lists the core keeps.
public sealed record AddCustomFilterList(Guid Id, string Url) : Intent {
    #region Actions - Content blocking

    internal override IReadOnlyList<Change> Route(OhmApp app) =>
        app.ChangeFilterSubscriptions(() => ContentBlockingLedger.Address(Url) is { } address && FilterList.At(address) is { } known
            ? app.Device.ChooseFilterLists([(known, true)], app.Filters.StartsOn)
            : app.Device.AddCustomFilterList(Id, Url));

    #endregion
}
