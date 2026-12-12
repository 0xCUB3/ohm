using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The menu that decides what the site at `Origin` may use in the Space
/// `SpaceId`, as the Mac's `SiteControlsPermissionsPage` lays it out for one
/// capability: back to Ask, allowed where the system does not ask itself,
/// or blocked.
public sealed record SitePermissionMenu(Guid SpaceId, SiteOrigin Origin, SitePermission Permission) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        var subject = new SitePermissionMenuSubject(SpaceId, Origin, Permission, Detail: null);
        return new MenuBuilder()
            .Add(SitePermissionMenuAction.Ask.Row(subject))
            .Add(SitePermissionMenuAction.Allow.Row(subject))
            .Add(SitePermissionMenuAction.Block.Row(subject))
            .Build();
    }

    #endregion
}
