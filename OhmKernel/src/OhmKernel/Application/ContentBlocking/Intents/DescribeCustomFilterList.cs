using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Calls the filter list the person added as `Id` what they do, or what it
/// calls itself without a name, and lists it in `Group`.
public sealed record DescribeCustomFilterList(Guid Id, string? Name, string? Summary, FilterListGroup Group) : Intent {
    #region Actions - Content blocking

    internal override IReadOnlyList<Change> Route(OhmApp app) =>
        app.ChangeFilters(() => app.Device.DescribeCustomFilterList(Id, Name, Summary, Group));

    #endregion
}
