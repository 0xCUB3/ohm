using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Checks whether `Url` can be added as a custom filter list now, or returns
/// the localized message explaining why not (invalid address or list limit).
public sealed record CheckCustomFilterList(string Url) : Query<CustomFilterListCheck> {
    #region Actions - Answering

    internal override CustomFilterListCheck Answer(OhmApp app) => app.Device.CheckCustomFilterList(Url);

    #endregion
}
