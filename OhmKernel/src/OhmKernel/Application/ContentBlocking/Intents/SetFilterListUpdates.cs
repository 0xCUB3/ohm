using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Lets the filter list `Id`, a catalog one or one the person added, update by
/// itself, or keeps it as it is until they update the lists.
public sealed record SetFilterListUpdates(Guid Id, bool UpdatesItself) : Intent {
    #region Actions - Content blocking

    internal override IReadOnlyList<Change> Route(OhmApp app) =>
        app.ChangeFilterSchedule(() => app.Device.SetFilterListUpdates(Id, UpdatesItself));

    #endregion
}
