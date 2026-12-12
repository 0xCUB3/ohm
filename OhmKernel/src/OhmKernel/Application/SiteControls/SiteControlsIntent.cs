using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Work authorized for a document shown by Site Controls.
public abstract record SiteControlsIntent(SiteControlTarget Target) : Intent {
    #region Abstract Methods

    /// Commits in the same turn that validated the document.
    internal abstract void Apply(OhmApp app, Page page, ChangeFeed changes);

    #endregion

    #region Actions - Routing

    /// Refuses before any work if the window, page, document or origin changed.
    internal sealed override IReadOnlyList<Change> Route(OhmApp app) =>
        app.Turn(changes => Apply(app, Target.Require(app), changes));

    #endregion
}
