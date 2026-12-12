using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Floats a sample Peek over the Settings the person is using, as the Mac's
/// Test Peek button does, so they can try the Peek they chose. The window in
/// use performs it, through `PresentSamplePeek`.
public sealed record ShowSamplePeek : Intent {
    #region Actions - Routing

    internal override IReadOnlyList<Change> Route(OhmApp app) =>
        app.Turn(changes => changes.Publish(new PlatformActionRequested(WindowId: null, new PresentSamplePeek())));

    #endregion
}
