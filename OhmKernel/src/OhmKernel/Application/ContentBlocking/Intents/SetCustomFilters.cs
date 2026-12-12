using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Replaces the person's own filters, in the lists' syntax, which every Space
/// that blocks applies beside the lists. Refused for filters longer than the
/// core keeps.
public sealed record SetCustomFilters(string Text) : Intent {
    #region Actions - Content blocking

    internal override IReadOnlyList<Change> Route(OhmApp app) =>
        app.ChangeFilterSubscriptions(() => app.Device.SetCustomFilters(Text));

    #endregion
}
