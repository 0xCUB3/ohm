using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Site Controls for an Apple surface that already holds the page. Resolves
/// its window in the core and applies the same visibility and access checks.
public sealed record PageSiteControls(Guid PageId, bool HasCertificate) : Query<SiteControlsContent> {
    #region Actions - Answering

    internal override SiteControlsContent Answer(OhmApp app) {
        var page = app.Pages.Hosted(PageId) ?? throw new Rejected(new UnknownPage(PageId));
        return new SiteControls(page.WindowId, PageId, HasCertificate).Answer(app);
    }

    #endregion
}
