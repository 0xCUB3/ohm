using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Turns every catalog list on or off as it starts. The lists the person added
/// and their own filters stay.
public sealed record ResetFilterLists : Intent {
    #region Actions - Content blocking

    internal override IReadOnlyList<Change> Route(OhmApp app) =>
        app.ChangeFilterSubscriptions(app.Device.ResetFilterLists);

    #endregion
}
