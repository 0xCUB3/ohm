using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Blocks ads and trackers on every page in every Space, or nowhere. The lists
/// stay as they are either way.
public sealed record SetContentBlocking(bool IsOn) : Intent {
    #region Actions - Content blocking

    internal override IReadOnlyList<Change> Route(OhmApp app) =>
        app.ChangeFilterSubscriptions(() => app.Device.SetBlocksContent(IsOn));

    #endregion
}
