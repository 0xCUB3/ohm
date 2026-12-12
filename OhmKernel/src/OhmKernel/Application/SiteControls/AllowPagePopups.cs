using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Saves the popup allowance for the document that showed the blocked-pop-up notice.
public sealed record AllowPagePopups(SiteControlTarget Target) : SiteControlsIntent(Target) {
    #region Actions - Permissions

    /// Saves through the regular site permission ledger before the window resumes the popup.
    internal override void Apply(OhmApp app, Page page, ChangeFeed changes) {
        if (Target.Origin is not { IsValid: true } origin || !page.Engine.Supports(EngineCapability.Popups))
            throw new Rejected(new UnknownPage(page.Id));
        var current = app.Device.Answer(new SiteDecision(SpaceId: page.SpaceId, Origin: origin,
            Permission: SitePermission.Popups, Detail: null));
        if (current.Decision.Grants) throw new Rejected(new UnknownPage(page.Id));
        app.Device.Handle(new DecideSitePermission(SpaceId: page.SpaceId, Origin: origin, Permission: SitePermission.Popups,
            Detail: null, Decision: SitePermissionDecision.GrantPersistently), app.DeviceTurn(changes));
    }

    #endregion
}
