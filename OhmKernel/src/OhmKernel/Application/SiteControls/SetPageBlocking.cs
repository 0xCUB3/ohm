using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Changes content blocking for the site of the document that offered the switch.
public sealed record SetPageBlocking(SiteControlTarget Target, bool Blocks) : SiteControlsIntent(Target) {
    #region Actions - Blocking

    /// Uses the existing device-wide blocking ledger.
    internal override void Apply(OhmApp app, Page page, ChangeFeed changes) {
        if (Target.Origin is not { IsValid: true } origin || !page.Engine.Supports(EngineCapability.ContentBlocking)
            || !app.Device.Blocks(page.SpaceId, origin: null))
            throw new Rejected(new UnknownPage(page.Id));
        app.Device.SetBlocking(page.SpaceId, origin, Blocks, changes);
    }

    #endregion
}
