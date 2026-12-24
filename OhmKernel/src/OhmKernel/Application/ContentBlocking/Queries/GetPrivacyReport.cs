using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// What Ohm blocked over the last 30 days in the profile the Space `SpaceId`
/// browses with, empty for a private one. Refused while the Space is locked or
/// being deleted, since it names the websites visited in it.
public sealed record GetPrivacyReport(Guid WorkspaceId, Guid SpaceId) : Query<PrivacyReport> {
    #region Actions - Answering

    internal override PrivacyReport Answer(OhmApp app) =>
        app.Device.PrivacyReport(app.Pages.Hosting(app.Device.Workspace(WorkspaceId), SpaceId), app.Clock.Now);

    #endregion
}
