using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Removes the filter list the person added as `Id`, and its copy.
public sealed record RemoveCustomFilterList(Guid Id) : Intent {
    #region Actions - Content blocking

    internal override IReadOnlyList<Change> Route(OhmApp app) =>
        app.ChangeFilterSubscriptions(() => app.Device.RemoveCustomFilterList(Id));

    #endregion
}
