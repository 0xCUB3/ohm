using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Clears a category of data for the site of the document that offered the action.
public sealed record ClearPageSiteData(SiteControlTarget Target, BrowsingDataCategory Category, Guid RequestId) : SiteControlsIntent(Target) {
    #region Actions - Site data

    /// Uses the existing site-data erasure for the validated page's profile and origin.
    internal override void Apply(OhmApp app, Page page, ChangeFeed changes) {
        if (Target.Origin is not { IsValid: true } origin) throw new Rejected(new UnknownPage(page.Id));
        var intent = new DeleteSiteData(RequestId: RequestId, ProfileId: page.ProfileId, Ephemeral: app.Device.IsPrivate(page.SpaceId),
            Hosts: [origin.Host], Categories: [Category]);
        intent.Guard(app.Device);
        app.DataDeletions.Handle(intent, changes, app.Issue);
    }

    #endregion
}
