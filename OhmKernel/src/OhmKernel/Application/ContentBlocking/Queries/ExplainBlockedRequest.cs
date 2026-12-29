using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Explains whether and why Ohm's content filter blocks a network request from
/// `SourceUrl` to `Url` in `SpaceId`, naming the matching filter rule and list.
public sealed record ExplainBlockedRequest(
    Guid SpaceId,
    string Url,
    string SourceUrl,
    BlockedRequestKind ResourceKind) : Query<BlockedRequestExplanation> {
    #region Actions - Answering

    internal override BlockedRequestExplanation Answer(OhmApp app) {
        bool blockingEnabled = app.Device.Blocks(origin: null);
        var origin = new WebAddress(SourceUrl).Origin;
        bool siteExempt = blockingEnabled && origin is not null && !app.Device.Blocks(origin);
        return app.Filters.Explain(blockingEnabled, siteExempt, Url, SourceUrl, ResourceKind.RequestKind);
    }

    #endregion
}
