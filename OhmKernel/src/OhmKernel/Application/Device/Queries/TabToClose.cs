using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The tab Close Tab closes in `WindowId`, or none when only the window is
/// left to close; see `Device.TabToClose`.
public sealed record TabToClose(Guid WindowId) : Query<ClosingTab> {
    #region Actions - Answering

    internal override ClosingTab Answer(OhmApp app) => new(app.Device.TabToClose(app.Device.Opened(WindowId))?.Id);

    #endregion
}
