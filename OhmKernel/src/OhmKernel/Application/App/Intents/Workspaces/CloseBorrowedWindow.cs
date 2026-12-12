using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Discards a borrowed window and its workspace. It never closes or erases
/// the Space that lent its profile, and repeating the close has no effect.
public sealed record CloseBorrowedWindow(Guid WindowId) : WorkspaceIntent {
    #region Actions - App

    internal override void Apply(OhmApp app) => app.CloseBorrowedWindow(WindowId);

    #endregion
}
