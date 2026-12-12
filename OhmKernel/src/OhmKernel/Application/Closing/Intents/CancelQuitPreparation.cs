using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Cancels this window's pending quit after its interface reloads or its
/// preparation fails. A quit that already settled changes nothing.
public sealed record CancelQuitPreparation(Guid RequestId) : CloseIntent(RequestId) {
    #region Actions - Closing

    internal override void Apply(ClosePreparations preparations, ChangeFeed changes, Action<Engine, EngineCommand> issue) =>
        preparations.CancelQuit(RequestId, changes);

    #endregion
}
