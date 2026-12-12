using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A decision chosen for what the site at `Origin` may use in the Space
/// `SpaceId`, narrowed by `Detail` where it asks for it more than one way.
public sealed record SitePermissionChoice(Guid SpaceId, SiteOrigin Origin, SitePermission Permission, string? Detail,
    SitePermissionMenuAction Action) : MenuChoice {
    #region Actions - Choosing

    internal override void Perform(MenuTurn turn) => Action.Run(new(SpaceId, Origin, Permission, Detail), turn);

    #endregion
}
