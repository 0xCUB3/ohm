using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Applies the filter list `Id`, a catalog one or one the person added, on the
/// websites `Scope` says alone.
public sealed record SetFilterListScope(Guid Id, FilterListScope Scope) : Intent {
    #region Actions - Content blocking

    internal override IReadOnlyList<Change> Route(OhmApp app) =>
        app.ChangeFilterSubscriptions(() => app.Device.SetFilterListScope(Id, Scope));

    #endregion
}
