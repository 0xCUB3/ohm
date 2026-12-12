using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// An intent about which workspaces this device's windows may show: opening
/// one, borrowing a Space into one and closing one. The core gives each
/// workspace its identity and publishes `WorkspaceOpened` with its whole
/// session, which every later change to that session names.
public abstract record WorkspaceIntent : Intent {
    #region Abstract Methods

    /// Runs the intent on the app's workspaces. What it changes joins the
    /// pending batch, in the order it happened. The caller holds the lock.
    internal abstract void Apply(OhmApp app);

    #endregion

    #region Actions - Routing

    internal sealed override IReadOnlyList<Change> Route(OhmApp app) => app.Turn(_ => app.Handle(this));

    #endregion
}
