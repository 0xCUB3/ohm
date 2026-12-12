using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Turns the filter list the person added as `Id` on or off.
public sealed record SetCustomFilterList(Guid Id, bool IsOn) : Intent {
    #region Actions - Content blocking

    internal override IReadOnlyList<Change> Route(OhmApp app) =>
        app.ChangeFilterSubscriptions(() => app.Device.ChooseCustomFilterList(Id, IsOn));

    #endregion
}
