using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The server of what `Id` names said the device's copy is still current.
public sealed record FilterDownloadNotModified(Guid Id) : Intent {
    #region Actions - Content blocking

    internal override IReadOnlyList<Change> Route(OhmApp app) => app.ChangeFilters(() => app.Filters.NotModified(Id));

    #endregion
}
