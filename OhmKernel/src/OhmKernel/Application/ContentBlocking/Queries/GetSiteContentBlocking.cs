using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Every site where Ohm blocks no ads or trackers.
public sealed record GetSiteContentBlocking : Query<IReadOnlyList<SiteContentBlocking>> {
    #region Actions - Answering

    internal override IReadOnlyList<SiteContentBlocking> Answer(OhmApp app) => app.Device.BlockingSites;

    #endregion
}
