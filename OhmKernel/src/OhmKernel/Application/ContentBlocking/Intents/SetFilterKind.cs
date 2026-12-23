using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Turns what a kind's switch covers on, with the lists recommended for it
/// alone, or off.
public sealed record SetFilterKind(ContentBlockKind Kind, bool IsOn) : Intent {
    #region Actions - Content blocking

    internal override IReadOnlyList<Change> Route(OhmApp app) =>
        app.ChangeFilterSubscriptions(() =>
            app.Device.ChooseFilterLists(app.Filters.Switched(Kind, IsOn), app.Filters.StartsOn));

    #endregion
}
