using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// What Remove All on a Space's website data commits, asked when the person
/// presses it, as the Mac's `BrowserWebsiteDataSection` asks before removing
/// every site's data: the question naming the Space, its message saying
/// whether the group's other Spaces are signed out too, and, once confirmed,
/// the deletion `RequestId` names of every site's cookies, storage and cache
/// in the Space's profile, of all time, in memory alone for a private
/// window's. The platform names the request, so it can say how it went.
/// Refused with `UnknownWorkspace` or `UnknownSpace`.
[RefreshedBy(typeof(SpaceSettingsChanged), typeof(SpacesChanged), typeof(WorkspaceChanged))]
public sealed record WebsiteDataRemoval(Guid WorkspaceId, Guid SpaceId, Guid RequestId) : Query<SettingsConfirmedCommit> {
    #region Actions - Answering

    internal override SettingsConfirmedCommit Answer(OhmApp app) {
        var context = SettingsPageContext.Create(app, WorkspaceId, [], SpaceId);
        var space = context.Space;
        return new SettingsConfirmedCommit(
            new SettingsLabelNamedText(SettingsLabel.RemoveAllWebsiteDataQuestion, new SettingsLiteralText(space.Settings.Name)),
            new SettingsLabelText(context.SharingPrimary is null ? SettingsLabel.SignedOutOfSpace : SettingsLabel.SignedOutOfGroup),
            new SettingsLabelText(SettingsLabel.RemoveAll), IsDestructive: true,
            new DeleteBrowsingData(RequestId, space.ProfileId, context.WorkspaceKind.IsPrivate, BrowsingDataRange.AllTime,
                [.. BrowsingDataCategory.All.Where(category => category.ClearsBySite)]));
    }

    #endregion
}
