using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The menu of a saved site permission's row in the Space `SpaceId`'s
/// privacy settings, as the Mac's `BrowserSitePermissionRecordRow` lays it
/// out: allowed, where neither the system nor the app's settings decide;
/// blocked; then forgetting the choice. A choice the Space no longer keeps
/// answers no rows.
public sealed record SitePermissionRecordMenu(Guid SpaceId, Guid RecordId) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        var groups = app.Device.PermissionGroups();
        SitePermissionRecordState? record;
        lock (app.Device.Gate) record = app.Device.PermissionRecords(SpaceId, groups).FirstOrDefault(kept => kept.Id == RecordId);
        if (record is null) return new([]);
        var subject = new SitePermissionMenuSubject(record.SpaceId, record.Origin, record.Permission, record.Detail);
        return new MenuBuilder()
            .Add(SitePermissionMenuAction.Allow.Row(subject))
            .Add(SitePermissionMenuAction.Block.Row(subject))
            .Separator()
            .Add(ForgetSitePermissionChoice.Row(record))
            .Build();
    }

    #endregion
}
