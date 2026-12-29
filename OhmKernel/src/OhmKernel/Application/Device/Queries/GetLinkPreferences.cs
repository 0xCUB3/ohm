using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// This device's link preferences.
public sealed record GetLinkPreferences : Query<LinkPreferences> {
    #region Actions - Answering

    internal override LinkPreferences Answer(OhmApp app) => app.Device.Links;

    #endregion
}
