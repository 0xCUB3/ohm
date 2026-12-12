using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Verifies that the offered document is still current before the platform acts.
public sealed record AcceptSiteControl(SiteControlTarget Target) : SiteControlsIntent(Target) {
    #region Actions - Acceptance

    /// The platform performs the view action after this acceptance.
    internal override void Apply(OhmApp app, Page page, ChangeFeed changes) { }

    #endregion
}
