using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Updates the filter lists as often as `Schedule` says.
public sealed record SetFilterSchedule(FilterUpdateSchedule Schedule) : Intent {
    #region Actions - Content blocking

    internal override IReadOnlyList<Change> Route(OhmApp app) =>
        app.ChangeFilterSchedule(() => app.Device.SetFilterSchedule(Schedule));

    #endregion
}
